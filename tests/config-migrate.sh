#!/bin/bash
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp cfgmig

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

# shellcheck source=/dev/null
. "$REPO/bin/lib-config.sh"

mk_home() {
  local h
  h=$(mktemp -d "${TMPDIR:-/tmp}/cfgmig-home.XXXXXX")
  mkdir -p "$h/.claude/autodream"
  printf '%s' "$h"
}

echo "# config-migrate: legacy-only config moves to ~/.autodream/config and deletes old"
H=$(mk_home)
printf 'AUTODREAM_ADAPTERS=claude,codex\nFANOUT=4\n' > "$H/.claude/autodream/config"
chmod 600 "$H/.claude/autodream/config"
got=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" 2>"$H/err")
assert_eq "$got" "$H/.autodream/config" "returns canonical ~/.autodream/config"
[ -f "$H/.autodream/config" ] && ok "new config exists" || no "new config exists"
[ ! -e "$H/.claude/autodream/config" ] && ok "old config was deleted" || no "old config was deleted"
grep -qxF 'AUTODREAM_ADAPTERS=claude,codex' "$H/.autodream/config" && ok "preserved adapter line" || no "preserved adapter line"
grep -qxF 'FANOUT=4' "$H/.autodream/config" && ok "preserved FANOUT line" || no "preserved FANOUT line"
got2=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" 2>"$H/err2")
assert_eq "$got2" "$H/.autodream/config" "second call stays on ~/.autodream/config"
[ ! -s "$H/err2" ] && ok "second call is a quiet no-op" || no "second call is a quiet no-op"

echo "# config-migrate: 3-way merge resolves old-only, new-only, base-default, and conflicts"
H=$(mk_home)
mkdir -p "$H/.autodream"
cat > "$H/.claude/autodream/config" <<'EOF'
AUTODREAM_TRIAGE_SURFACE=inline
AUTODREAM_REVIEW_MODEL=sonnet
AUTODREAM_ADAPTERS=claude,codex,agy
FANOUT=12
AUTODREAM_L1_EFFORT=low
EOF
cat > "$H/.autodream/config" <<'EOF'
AUTODREAM_TRIAGE_SURFACE=cmux
AUTODREAM_REVIEW_MODEL=opus
AUTODREAM_WEB_PORT=49000
FANOUT=6
AUTODREAM_L1_EFFORT=low
EOF
got=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" 2>"$H/err")
assert_eq "$got" "$H/.autodream/config" "returns ~/.autodream/config after 3-way merge"
[ ! -e "$H/.claude/autodream/config" ] && ok "old config deleted after 3-way merge" || no "old config deleted after 3-way merge"
grep -qxF 'AUTODREAM_TRIAGE_SURFACE=inline' "$H/.autodream/config" && ok "old custom value beats new when new equals base default (cmux)" || no "old custom value beats new when new equals base default (cmux)"
grep -qxF 'AUTODREAM_REVIEW_MODEL=sonnet' "$H/.autodream/config" && ok "old custom value beats new when new equals commented base default (opus)" || no "old custom value beats new when new equals commented base default (opus)"
grep -qxF 'AUTODREAM_WEB_PORT=49000' "$H/.autodream/config" && ok "new-only key kept" || no "new-only key kept"
grep -qxF 'AUTODREAM_ADAPTERS=claude,codex,agy' "$H/.autodream/config" && ok "old-only key carried over" || no "old-only key carried over"
assert_eq "$(grep -c '^AUTODREAM_L1_EFFORT=' "$H/.autodream/config")" "1" "identical key deduplicated"
grep -qxF 'FANOUT=6' "$H/.autodream/config" && ok "true conflict keeps newer value active" || no "true conflict keeps newer value active"
grep -qF '# autodream-merge-conflict (from legacy config): FANOUT=12' "$H/.autodream/config" && ok "true conflict preserves legacy value as comment" || no "true conflict preserves legacy value as comment"
grep -qF 'FANOUT' "$H/err" && ok "conflict logged to stderr" || no "conflict logged to stderr"

echo "# config-migrate: base default in old does not overwrite customized value in new"
H=$(mk_home)
mkdir -p "$H/.autodream"
printf 'AUTODREAM_TRIAGE_SURFACE=cmux\n' > "$H/.claude/autodream/config"
printf 'AUTODREAM_TRIAGE_SURFACE=inline\n' > "$H/.autodream/config"
HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" >/dev/null 2>&1
grep -qxF 'AUTODREAM_TRIAGE_SURFACE=inline' "$H/.autodream/config" && ok "new custom value beats old base default" || no "new custom value beats old base default"
if grep -q 'autodream-merge-conflict' "$H/.autodream/config"; then
  no "base-default resolution is not flagged as a conflict"
else
  ok "base-default resolution is not flagged as a conflict"
fi

echo "# config-migrate: dry-run, explicit AUTODREAM_CONFIG, and custom AUTODREAM_DIR"
H=$(mk_home)
printf 'FANOUT=9\n' > "$H/.claude/autodream/config"
got=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" 1 2>"$H/dry.err")
assert_eq "$got" "$H/.autodream/config" "dry-run reports canonical path"
[ -f "$H/.claude/autodream/config" ] && ok "dry-run leaves old config untouched" || no "dry-run leaves old config untouched"
[ ! -e "$H/.autodream/config" ] && ok "dry-run creates no new config" || no "dry-run creates no new config"
grep -qF '[dry-run] migrate config' "$H/dry.err" && ok "dry-run logs migration notice" || no "dry-run logs migration notice"

got=$(HOME="$H" AUTODREAM_CONFIG="$H/custom.cfg" resolve_autodream_config "$H/.claude/autodream" 2>/dev/null)
assert_eq "$got" "$H/custom.cfg" "explicit AUTODREAM_CONFIG wins without migrating"
[ -f "$H/.claude/autodream/config" ] && ok "explicit AUTODREAM_CONFIG leaves legacy untouched" || no "explicit AUTODREAM_CONFIG leaves legacy untouched"

got=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/sandbox/autodream" 2>/dev/null)
assert_eq "$got" "$H/sandbox/autodream/config" "custom AUTODREAM_DIR uses its own config"
[ -f "$H/.claude/autodream/config" ] && ok "custom AUTODREAM_DIR leaves legacy untouched" || no "custom AUTODREAM_DIR leaves legacy untouched"

echo "# config-migrate: fails closed if destination cannot be written"
if [ "$(id -u)" = "0" ]; then
  ok "running as root; unwritable dir check skipped"
else
  H=$(mk_home)
  mkdir -p "$H/.autodream"
  printf 'FANOUT=5\n' > "$H/.claude/autodream/config"
  chmod 500 "$H/.autodream"
  got=$(HOME="$H" AUTODREAM_CONFIG="" resolve_autodream_config "$H/.claude/autodream" 2>/dev/null)
  chmod 700 "$H/.autodream"
  assert_eq "$got" "$H/.claude/autodream/config" "falls back to legacy path when ~/.autodream is unwritable"
  [ -f "$H/.claude/autodream/config" ] && ok "legacy config stays intact on failure" || no "legacy config stays intact on failure"
fi

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
