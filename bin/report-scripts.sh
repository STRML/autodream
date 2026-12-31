#!/usr/bin/env bash
set -u
set -f   # args are literal words: a `*` in the conf must never glob

_pp="$(dirname "${BASH_SOURCE[0]}")/portable.sh"
[ -r "$_pp" ] || _pp="$(dirname "$(readlink "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/portable.sh"
# shellcheck source=/dev/null
. "$_pp"

AUTODREAM_DIR="${AUTODREAM_DIR:-$HOME/.claude/autodream}"
CONF="$AUTODREAM_DIR/report-scripts.conf"
TIMEOUT_S="${AUTODREAM_REPORT_TIMEOUT:-60}"
MAX_BYTES="${AUTODREAM_REPORT_MAX_BYTES:-100000}"
case "$TIMEOUT_S" in ''|*[!0-9]*) TIMEOUT_S=60 ;; esac
case "$MAX_BYTES" in ''|*[!0-9]*) MAX_BYTES=100000 ;; esac
KILL_GRACE="${AUTODREAM_REPORT_KILL_GRACE:-5}"
case "$KILL_GRACE" in ''|*[!0-9]*) KILL_GRACE=5 ;; esac
TIMEOUT_S=$((10#$TIMEOUT_S)); MAX_BYTES=$((10#$MAX_BYTES)); KILL_GRACE=$((10#$KILL_GRACE))
PROBE_TIMEOUT_S=5
[ "$TIMEOUT_S" -gt 0 ] || TIMEOUT_S=60
[ "$MAX_BYTES" -gt 0 ] || MAX_BYTES=100000
[ "$KILL_GRACE" -gt 0 ] || KILL_GRACE=5
FILE_LIMIT_KB=$((MAX_BYTES * 4 / 1024 + 1))

DISCLAIM_PY='
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
SETEXEC = 0x40
def c_strings(items):
    return (ctypes.c_char_p * (len(items) + 1))(*items)
def check(rc):
    if rc:
        raise OSError(rc, os.strerror(rc))
argv = c_strings([os.fsencode(a) for a in sys.argv[1:]])
env = c_strings([k + b"=" + v for k, v in os.environb.items()])
attr = ctypes.c_void_p()
check(libc.posix_spawnattr_init(ctypes.byref(attr)))
check(libc.posix_spawnattr_setflags(ctypes.byref(attr), ctypes.c_short(SETEXEC)))
check(libc.responsibility_spawnattrs_setdisclaim(ctypes.byref(attr), 1))
check(libc.posix_spawnp(None, argv[0], None, ctypes.byref(attr), argv, env))
'

SUPERVISE_PY='
import ctypes, os, signal, sys, time
libc = ctypes.CDLL(None, use_errno=True)
ME = os.getpid()
DARWIN = sys.platform == "darwin"
SUBREAPER = 36
CS_OPS_STATUS, CS_PLATFORM_BINARY = 0, 0x4000000
PIDT_SHORTBSDINFO, SHORTBSDINFO_WORDS = 13, 16
APPLE_PYTHON = 3
TICK = 0.02
SETTLE = 0.2
child = None
statuses = {}
stopping = []
known = set()
strangers = set()

def reap():
    while True:
        try:
            pid, status = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            return False
        if pid == 0:
            return True
        if pid == child:
            statuses[pid] = status

def darwin_owners():
    responsible = libc.responsibility_get_pid_responsible_for_pid
    if responsible(ME) != ME:
        raise OSError("this process is not responsible for its descendants")
    size = libc.proc_listallpids(None, 0) + 1024
    pids = (ctypes.c_int * size)()
    count = libc.proc_listallpids(pids, ctypes.sizeof(pids))
    if not 0 < count < size:
        raise OSError("the process list could not be read")
    info = (ctypes.c_uint32 * SHORTBSDINFO_WORDS)()
    size = ctypes.sizeof(info)
    owners = {}
    for pid in filter(None, pids[:count]):
        owners[pid] = {responsible(pid)}
        if libc.proc_pidinfo(pid, PIDT_SHORTBSDINFO, ctypes.c_uint64(0), info, size) == size:
            owners[pid].add(info[1])
    return owners

def linux_owners():
    owners = {}
    for name in os.listdir("/proc"):
        if not (name.isascii() and name.isdigit()):
            continue
        try:
            with open("/proc/" + name + "/stat", "rb") as f:
                owners[int(name)] = {int(f.read().rpartition(b")")[2].split()[1])}
        except (FileNotFoundError, ProcessLookupError, PermissionError, IndexError):
            continue
    return owners

def family():
    owners = darwin_owners() if DARWIN else linux_owners()
    if ME not in owners:
        raise OSError("the process list does not name this process")
    members, found = set(), {ME} | (known & owners.keys())
    while found:
        members |= found
        found = {p for p, by in owners.items() if by & members} - members - strangers
    return members - {ME}

def scan():
    global known
    has_children = reap()
    if not DARWIN and not has_children:
        return set()
    known = family()
    if child is not None and child not in statuses:
        known.add(child)
    if has_children and not known:
        raise OSError("the process list does not name a running child")
    return known

def descendants():
    return scan() or scan()

def gone_within(seconds, sig=None):
    deadline = time.monotonic() + seconds
    signalled = set()
    while True:
        alive = descendants()
        if not alive:
            return True
        if time.monotonic() >= deadline:
            return False
        for pid in alive - signalled if sig else ():
            try:
                os.kill(pid, sig)
            except (ProcessLookupError, PermissionError):
                pass
        signalled |= alive
        time.sleep(TICK)

def stop_leftovers(grace, timed_out):
    if not timed_out and gone_within(SETTLE):
        return ""
    if gone_within(grace, signal.SIGTERM) or gone_within(grace, signal.SIGKILL):
        return "stopped"
    return "alive"

if sys.version_info < (3, 8):
    raise OSError("os.posix_spawnp needs Python 3.8")
if not DARWIN and libc.prctl(SUBREAPER, 1, 0, 0, 0):
    raise OSError(ctypes.get_errno(), "PR_SET_CHILD_SUBREAPER")
strangers = family()
if len(sys.argv) == 1:
    flags = ctypes.c_uint32()
    if DARWIN and libc.csops(ME, CS_OPS_STATUS, ctypes.byref(flags), ctypes.sizeof(flags)):
        raise OSError(ctypes.get_errno(), "csops")
    sys.exit(APPLE_PYTHON if flags.value & CS_PLATFORM_BINARY else 0)

left_flag, timeout_flag, grace = sys.argv[1], sys.argv[2], int(sys.argv[3])
signal.signal(signal.SIGTERM, lambda *_: stopping.append(True))
child = os.posix_spawnp(sys.argv[4], sys.argv[4:], os.environ, setsigdef=[signal.SIGPIPE, signal.SIGXFSZ])
while not stopping and child not in statuses:
    reap()
    time.sleep(TICK)
reap()
timed_out = child not in statuses
try:
    verdict = stop_leftovers(grace, timed_out)
except OSError as e:
    print("report-scripts:", e, file=sys.stderr)
    verdict = "unknown"
    if child not in statuses:
        os.kill(child, signal.SIGKILL)
        time.sleep(SETTLE)
reap()
with open(left_flag + ".tmp", "w") as f:
    f.write(verdict)
os.replace(left_flag + ".tmp", left_flag)
if not timed_out:
    open(timeout_flag, "w").close()
status = statuses.get(child, signal.SIGKILL)
os._exit(128 + os.WTERMSIG(status) if os.WIFSIGNALED(status) else os.WEXITSTATUS(status))
'

can_supervise() {
  local work="$1" rc
  SUPERVISOR=(python3 -I -S -c "$SUPERVISE_PY")
  [ "$(uname -s)" != Darwin ] || SUPERVISOR=(python3 -I -S -c "$DISCLAIM_PY" "${SUPERVISOR[@]}")
  run_bounded "$PROBE_TIMEOUT_S" "$work/probe.timeout" "$work/probe.left" "$$.probe.$RANDOM" "${SUPERVISOR[@]}" >/dev/null 2>&1 </dev/null
  rc=$?
  [ ! -s "$work/probe.timeout" ] || return 1
  case "$rc" in
    0) return 0 ;;
    3) echo "report-scripts: python3 is Apple's own build, so a leftover child that clears its environment and is not an Apple binary can go unseen" >&2 ;;
    *) return 1 ;;
  esac
}

choose_supervision() {
  SUPERVISED=no
  if can_supervise "$1"; then SUPERVISED=yes
  else echo "report-scripts: no kernel process tracking here, so a leftover child can go unseen" >&2; fi
}

utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

expand_path() {
  case "$1" in
    \~/*) printf '%s' "$HOME/${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

hash_of() {
  case "$1" in /*) ;; *) printf -- '-'; return 0 ;; esac
  [ -f "$1" ] && [ -r "$1" ] || { printf -- '-'; return 0; }
  shasum -a 256 -- "$1" 2>/dev/null | cut -d' ' -f1 | grep -E '^[0-9a-f]{64}$' || printf -- '-'
}

tree_pids() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do tree_pids "$c"; done
  printf '%s\n' "$1"
}

settle_tree() {
  local p alive i=0 limit=$((KILL_GRACE * 10))
  while [ "$i" -lt "$limit" ]; do
    alive=0
    for p in $(cat "$1" 2>/dev/null); do if kill -0 "$p" 2>/dev/null; then alive=1; fi; done
    [ "$alive" = 0 ] && return 0
    sleep 0.1; i=$((i + 1))
  done
  for p in $(cat "$1" 2>/dev/null); do kill -s KILL "$p" 2>/dev/null || true; done
}

marked_pids() {
  local out found
  out=$(ps axeww -o pid=,command= 2>/dev/null) || return 2
  found=$(printf '%s\n' "$out" | grep -e "AUTODREAM_REPORT_[R]UN=$1\( \|\$\)" | awk '{ print $1 }')
  [ -n "$found" ] || return 1
  printf '%s\n' "$found"
}

kill_marked() {
  local sig="$1" tok="$2" p; shift 2
  for p in "$@"; do
    ps eww -o command= -p "$p" 2>/dev/null | grep -q -e "AUTODREAM_REPORT_[R]UN=$tok\( \|\$\)" && kill -s "$sig" "$p" 2>/dev/null
  done
  return 0
}

reap_marked() {
  local tok="$1" leftflag="$2" pids rc i=0 limit=$((KILL_GRACE * 10))
  pids=$(marked_pids "$tok"); rc=$?
  case "$rc" in
    1) return 0 ;;
    0) ;;
    *) [ "$SUPERVISED" = yes ] || printf 'unknown\n' >> "$leftflag"; return 0 ;;
  esac
  printf 'stopped\n' >> "$leftflag"
  kill_marked TERM "$tok" $pids
  while [ "$i" -lt "$limit" ]; do
    marked_pids "$tok" > /dev/null || return 0
    sleep 0.1; i=$((i + 1))
  done
  pids=$(marked_pids "$tok")
  kill_marked KILL "$tok" $pids
  sleep 0.2
  if marked_pids "$tok" > /dev/null; then printf 'alive\n' >> "$leftflag"; fi
}

leftover_reason() {
  local rc="$1" leftflag="$2"
  case "$(cat "$leftflag" 2>/dev/null)" in
    *alive*) printf 'FAILED: left a background process running after exit %s and it could not be stopped' "$rc" ;;
    *unknown*) printf 'FAILED: could not check whether the command left a process running after exit %s (the process check failed)' "$rc" ;;
    *) printf 'FAILED: left a background process running after exit %s; it was stopped' "$rc" ;;
  esac
}

timeout_reason() {
  local rc="$1" leftflag="$2" outcome="was stopped"
  case "$(cat "$leftflag" 2>/dev/null)" in
    *alive*) outcome="could not be stopped" ;;
    *unknown*) outcome="could not be checked for processes it left running" ;;
  esac
  printf 'FAILED: timed out after %ss and %s (exit %s)' "$TIMEOUT_S" "$outcome" "$rc"
}

run_bounded() {
  local secs="$1" flag="$2" leftflag="$3" tok="$4" kill_after="$KILL_GRACE" pid wd rc; shift 4
  if [ "$SUPERVISED" = yes ]; then
    kill_after=$((KILL_GRACE * 3))
    printf 'unknown\n' > "$leftflag"
    "${SUPERVISOR[@]}" "$leftflag" "$flag" "$KILL_GRACE" env "AUTODREAM_REPORT_RUN=$tok" "$@" & pid=$!
  else
    env "AUTODREAM_REPORT_RUN=$tok" "$@" & pid=$!
  fi
  ( sp=""; ended=""; starting=""
    trap 'ended=1; [ -z "$sp" ] || kill "$sp" 2>/dev/null; [ -n "$starting" ] || exit 0' TERM
    nap() {
      starting=1; sleep "$1" & sp=$!; starting=""
      [ -z "$ended" ] || kill "$sp"
      wait "$sp" || exit 0
      sp=""
    }
    nap "$secs"
    tree="$pid"; [ "$SUPERVISED" = yes ] || tree=$(tree_pids "$pid")
    printf '%s\n' "$tree" > "$flag"
    for p in $tree; do kill -s TERM "$p" 2>/dev/null || true; done
    nap "$kill_after"
    for p in $tree; do kill -s KILL "$p" 2>/dev/null || true; done ) >/dev/null 2>&1 & wd=$!
  wait "$pid"; rc=$?
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  if [ "$SUPERVISED" != yes ] && [ -s "$flag" ]; then settle_tree "$flag"; fi
  reap_marked "$tok" "$leftflag"
  return "$rc"
}

entry_hash() {
  local path="$1" h f fh a parts=""; shift
  h=$(hash_of "$path")
  if [ "$h" = "-" ]; then printf -- '-'; return 0; fi
  for a in "$@"; do
    f=$(expand_path "$a")
    case "$f" in /*) ;; *) f="$HOME/$f" ;; esac
    [ -f "$f" ] || continue
    fh=$(hash_of "$f")
    if [ "$fh" = "-" ]; then printf -- '-'; return 0; fi
    parts="$parts$f $fh"$'\n'
  done
  if [ -z "$parts" ]; then printf '%s' "$h"; return 0; fi
  printf '%s\n%s' "$h" "$parts" | shasum -a 256 2>/dev/null | cut -d' ' -f1 | grep -E '^[0-9a-f]{64}$' || printf -- '-'
}

snapshot() {
  [ -f "$CONF" ] || { printf '#absent\n'; return 0; }
  printf '#present\n'
  local line w2
  while IFS= read -r line || [ -n "$line" ]; do
    set -- $line
    [ $# -gt 0 ] || continue
    case "$1" in '#'*) continue ;; esac
    w2="${2:-}"
    if [ $# -ge 3 ]; then
      printf '%s\t%s\n' "$(entry_hash "$(expand_path "$w2")" "${@:3}")" "$line"
    else
      printf '%s\t%s\n' "$(entry_hash "$(expand_path "$w2")")" "$line"
    fi
  done < "$CONF"
}

collect() {
  local fdir="${1:-}" snapfile="${2:-}" checked=1
  [ -n "$fdir" ] && [ -d "$fdir" ] && [ -w "$fdir" ] || { echo "report-scripts: findings dir not writable: $fdir" >&2; return 1; }
  local work; work=$(mktemp -d "${TMPDIR:-/tmp}/report-scripts.XXXXXX") || { echo "report-scripts: no temp dir" >&2; return 1; }
  work=$(cd "$work" && pwd -P) || { echo "report-scripts: the temp dir is not usable" >&2; return 1; }
  find "$fdir" -maxdepth 1 \( -name 'report-*.md' -o -name report-index.txt \) -exec rm -f {} + \
    || { echo "report-scripts: could not remove the earlier report files in $fdir" >&2; rm -rf "$work"; return 1; }

  local rows="$work/rows" n=0 line want lineno=0 name path cmd_text rc reason status out err lname wfail=0 now tflag lflag
  local -a words args
  : > "$rows"
  local seen=" "

  if [ -z "$snapfile" ]; then
    snapfile="$work/snapshot"; checked=0
    snapshot > "$snapfile" || printf '#unavailable\n' > "$snapfile"
  fi
  local state; state=$(sed -n 1p "$snapfile" 2>/dev/null)

  if [ "$state" = "#present" ]; then
    SUPERVISED=""
    while IFS=$'\t' read -r want line || [ -n "$line" ]; do
      case "$want" in '#'*) continue ;; esac
      lineno=$((lineno + 1))
      read -r -a words <<< "$line"
      [ "${#words[@]}" -gt 0 ] || continue
      n=$((n + 1))
      name="${words[0]}"
      if ! printf '%s' "$name" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; then
        printf '(entry %s)\tinvalid\t-\tname "%s" is not [A-Za-z0-9._-]\n' "$lineno" "$name" >> "$rows"; continue
      fi
      lname=$(printf '%s' "$name" | tr 'A-Z' 'a-z')
      case "$seen" in *" $lname "*)
        printf '%s\tinvalid\t-\tduplicate name (names are compared ignoring case), the first entry keeps its file\n' "$name" >> "$rows"; continue ;;
      esac
      seen="$seen$lname "
      if [ "${#words[@]}" -lt 2 ]; then
        if write_report "$fdir" "$name" "(no command)" "not run" "FAILED: the entry has a name and no script path" "" ""; then
          printf '%s\tinvalid\t%s/report-%s.md\tno script path\n' "$name" "$fdir" "$name" >> "$rows"
        else
          wfail=1; printf '%s\twrite-failed\t-\tcould not write report-%s.md\n' "$name" "$name" >> "$rows"
        fi
        continue
      fi
      path=$(expand_path "${words[1]}")
      args=("${words[@]:2}")
      cmd_text="${words[*]:1}"

      status=ok; reason=""; rc=0; out="$work/out.$n"; err="$work/err.$n"; : > "$out"; : > "$err"
      case "$path" in
        /*) ;;
        *) status=invalid; reason="FAILED: not an absolute path ($path); write the full path or ~/..." ;;
      esac
      if [ "$status" = ok ] && [ ! -f "$path" ]; then status=missing; reason="FAILED: script not found: $path"; fi
      if [ "$status" = ok ] && [ ! -x "$path" ]; then status=missing; reason="FAILED: script is not executable: $path"; fi
      if [ "$status" = ok ] && [ "$checked" = 1 ]; then
        now=$(entry_hash "$path" ${args[@]+"${args[@]}"})
        if ! printf '%s' "$want" | grep -Eq '^[0-9a-f]{64}$' || [ "$now" != "$want" ]; then
          status=changed; reason="FAILED: the script changed since this run started, did not exist then, or could not be hashed; not run: $path"
        fi
      fi
      if [ "$status" != ok ]; then
        if write_report "$fdir" "$name" "$cmd_text" "not run" "$reason" "" ""; then
          printf '%s\t%s\t%s/report-%s.md\t%s\n' "$name" "$status" "$fdir" "$name" "${reason#FAILED: }" >> "$rows"
        else
          wfail=1; printf '%s\twrite-failed\t-\tcould not write report-%s.md\n' "$name" "$name" >> "$rows"
        fi
        continue
      fi

      [ -n "$SUPERVISED" ] || choose_supervision "$work"
      tflag="$work/timeout.$n"; : > "$tflag"
      lflag="$work/left.$n"; : > "$lflag"
      ( ulimit -f "$FILE_LIMIT_KB" 2>/dev/null; cd "$HOME" 2>/dev/null || cd /; run_bounded "$TIMEOUT_S" "$tflag" "$lflag" "$$.$n.$RANDOM" "$path" ${args[@]+"${args[@]}"} ) < /dev/null > "$out" 2> "$err"
      rc=$?
      if [ -s "$tflag" ]; then
        status=timeout; reason=$(timeout_reason "$rc" "$lflag")
      elif [ "$rc" -eq 153 ]; then
        status=failed; reason="FAILED: output exceeded the ${FILE_LIMIT_KB} KB per-file limit and was stopped (exit 153, SIGXFSZ)"
      elif [ -s "$lflag" ]; then
        status=failed; reason=$(leftover_reason "$rc" "$lflag")
      elif [ "$rc" -ne 0 ]; then
        status=failed; reason="FAILED: exited $rc"
      fi
      if write_report "$fdir" "$name" "$cmd_text" "exit $rc" "$reason" "$out" "$err"; then
        printf '%s\t%s\t%s/report-%s.md\t%s\n' "$name" "$status" "$fdir" "$name" "$cmd_text" >> "$rows"
      else
        wfail=1; printf '%s\twrite-failed\t-\tcould not write report-%s.md\n' "$name" "$name" >> "$rows"
      fi
    done < "$snapfile"   # its first line is the #present marker, which the loop skips as a comment
  fi

  local idx="$work/index"
  if [ "$n" -eq 0 ]; then
    case "$state" in
      '#present') printf '# report-scripts: none configured (%s has no entries)\n' "$CONF" > "$idx" ;;
      '#absent') printf '# report-scripts: none configured (no %s)\n' "$CONF" > "$idx" ;;
      *) printf '# report-scripts: unavailable (the allowlist %s could not be snapshotted before the run, so nothing was run)\n' "$CONF" > "$idx" ;;
    esac
  else
    printf '# report-scripts: %s entries from %s; columns: name, status, file, detail\n' "$n" "$CONF" > "$idx"
    cat "$rows" >> "$idx" || wfail=1
    [ "$(wc -l < "$rows" | tr -d ' ')" = "$n" ] || wfail=1
  fi
  cp "$idx" "$fdir/.report-index.tmp" && mv "$fdir/.report-index.tmp" "$fdir/report-index.txt" || wfail=1
  rm -rf "$work"
  return "$wfail"
}

write_report() {
  local fdir="$1" name="$2" cmd="$3" exit_text="$4" failure="$5" out="$6" err="$7"
  local tmp="$fdir/.report-$name.tmp" size=0
  printf '# report-%s: %s | %s | %s\n' "$name" "$cmd" "$exit_text" "$(utc_now)" > "$tmp" || return 1
  if [ -n "$failure" ]; then printf '%s\n' "$failure" >> "$tmp" || return 1; fi
  if [ -n "$out" ] && [ -f "$out" ]; then
    size=$(wc -c < "$out" | tr -d ' ')
    if [ "$size" -gt "$MAX_BYTES" ]; then
      head -c "$MAX_BYTES" "$out" >> "$tmp" || return 1
      printf '\n[truncated at %s of %s bytes]\n' "$MAX_BYTES" "$size" >> "$tmp" || return 1
    else
      cat "$out" >> "$tmp" || return 1
    fi
  fi
  if [ -n "$failure" ] && [ -n "$err" ] && [ -s "$err" ]; then
    printf -- '--- stderr (last 20 lines) ---\n' >> "$tmp" || return 1
    tail -n 20 "$err" | head -c 4000 >> "$tmp" || return 1
  fi
  mv "$tmp" "$fdir/report-$name.md"
}

case "${1:-}" in
  snapshot) snapshot; exit $? ;;
  collect) shift; collect "$@"; exit $? ;;
  *) echo "usage: report-scripts.sh snapshot | collect <findings-dir> [snapshot-file]" >&2; exit 64 ;;
esac
