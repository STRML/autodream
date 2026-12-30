#!/bin/bash
set -u

ADIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BIN=$(cd -P "$ADIR/../../bin" && pwd)

agy_bin() {
  local c
  if [ -n "${AGY_BIN:-}" ]; then printf '%s' "$AGY_BIN"; return 0; fi
  c=$(command -v agy 2>/dev/null || true)
  if [ -n "$c" ]; then printf '%s' "$c"; return 0; fi
  for c in "$HOME/.local/bin/agy" /Applications/cmux.app/Contents/Resources/bin/agy /opt/homebrew/bin/agy /usr/local/bin/agy; do
    if [ -x "$c" ]; then printf '%s' "$c"; return 0; fi
  done
  printf '%s' agy
}

publish_staged() {
  mv -f "$1" "$2" 2>/dev/null || { rm -f "$1"; exit 1; }
  [ -f "$2" ] || { rm -f "$2/$(basename "$1")" 2>/dev/null; exit 1; }
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift

case "$cmd" in

  enumerate)
    [ "$#" -ge 3 ] || exit 2
    find "$1" -type f -name 'transcript.jsonl' \
         -newermt "$2 00:00:00" \
         ! -newermt "$3 00:00:00" \
         -print0
    ;;

  normalize)
    [ "$#" -ge 2 ] || exit 2
    [ -r "$1" ] || exit 1
    [ ! -d "$2" ] || exit 1
    t=$(mktemp "$2.tmp.XXXXXX" 2>/dev/null) || exit 1
    cp "$1" "$t" 2>/dev/null || { rm -f "$t"; exit 1; }
    publish_staged "$t" "$2"
    ;;

  project)
    [ "$#" -ge 1 ] || exit 2
    [ -r "$1" ] || exit 1
    python3 -I "$ADIR/project.py" "$1"
    ;;

  stats)
    [ "$#" -ge 2 ] || exit 2
    [ -r "$1" ] || exit 1
    [ ! -d "$2" ] || exit 1
    t=$(mktemp "$2.tmp.XXXXXX" 2>/dev/null) || exit 1
    "$ADIR/stats.sh" "$1" "$t" || { rm -f "$t"; exit 1; }
    publish_staged "$t" "$2"
    ;;

  slim)
    [ "$#" -ge 2 ] || exit 2
    [ ! -d "$2" ] || exit 1
    t=$(mktemp "$2.tmp.XXXXXX" 2>/dev/null) || exit 1
    "$BIN/slim-transcript.sh" "$1" "$t" || { rm -f "$t"; exit 1; }
    publish_staged "$t" "$2"
    ;;

  is-self)
    [ "$#" -ge 1 ] || exit 2
    [ -r "$1" ] || exit 3
    if grep -m1 -E '"type"[[:space:]]*:[[:space:]]*"USER_INPUT"|"source"[[:space:]]*:[[:space:]]*"USER_EXPLICIT"' "$1" 2>/dev/null \
      | grep -qE 'Session transcript to analyze \(literal absolute path\)|Findings directory to aggregate \(literal absolute path\)|SESSION_PATH=|FINDINGS_DIR='; then
      exit 0
    fi
    exit 1
    ;;

  engine-bin)
    printf '%s\n' "$(agy_bin)"
    ;;

  l1-argv)
    [ "$#" -ge 1 ] && [ -n "$1" ] || exit 2
    printf '%s\0' "$ADIR/run-print.sh" "$(agy_bin)" \
      --model "$1" \
      --dangerously-skip-permissions \
      --disable-slash-commands \
      --output-format text
    ;;

  threads-argv|warmup-argv)
    [ "$#" -ge 1 ] && [ -n "$1" ] || exit 2
    printf '%s\0' "$ADIR/run-print.sh" "$(agy_bin)" \
      --model "$1" \
      --disable-slash-commands \
      --output-format text
    ;;

  l2-argv)
    if [ -n "${1:-}" ]; then
      printf '%s\0' "$ADIR/run-print.sh" "$(agy_bin)" \
        --model "$1" \
        --dangerously-skip-permissions \
        --disable-slash-commands \
        --output-format text
    else
      printf '%s\0' "$ADIR/run-print.sh" "$(agy_bin)" \
        --dangerously-skip-permissions \
        --disable-slash-commands \
        --output-format text
    fi
    ;;

  l1-env)
    :
    ;;

  l1-writes)
    nl_refuse() { case "$1" in *"
"*) printf 'l1-writes: refusing a path that holds a newline\n' >&2; exit 3 ;; esac; printf '%s\n' "$1"; }
    nl_refuse "$HOME/.gemini/antigravity-cli"
    old_ifs=$IFS; IFS=:; set -f
    for extra in ${AUTODREAM_L1_WRITES_EXTRA:-}; do [ -n "$extra" ] && nl_refuse "$extra"; done
    set +f; IFS=$old_ifs
    ;;

  skills-inventory)
    {
      for d in "$HOME"/.gemini/skills/*/ "$HOME"/.gemini/antigravity-cli/builtin/skills/*/ "$HOME"/.agents/skills/*/; do
        [ -f "$d/SKILL.md" ] || continue
        printf '%s\n' "$(basename "$d")"
      done
    } | LC_ALL=C sort -u
    ;;

  *)
    printf 'agy adapter: unknown subcommand: %s\n' "$cmd" >&2
    exit 2
    ;;
esac
