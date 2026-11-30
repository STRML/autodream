#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp procedures
T=$SUITE_TMP
BIN="$REPO/bin/procedures.sh"
pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

h(){ printf '%012x' "$1"; }
write_finding(){
  local dir=$1 hash=$2 json=$3
  mkdir -p "$dir"
  printf '%s\n' "$json" > "$dir/$hash.json"
}
run_procedures(){ /bin/bash "$BIN" "$T/findings" "$1" "${2:-14}"; }
row_count(){ tail -n +2 "$1" | wc -l | tr -d ' '; }

echo "# old findings without procedures count as unmeasured, while gated and errors are excluded"
today=2026-11-30
write_finding "$T/findings/$today" "$(h 1)" '{"findings":[],"procedures":[{"name":"sync-then-search","goal":"Find a value","steps":["sync","search"],"times":1,"quote":"rsync"}]}'
write_finding "$T/findings/$today" "$(h 2)" '{"findings":[]}'
write_finding "$T/findings/$today" "$(h 3)" '{"findings":[],"skipped":"below_noise_gate"}'
write_finding "$T/findings/$today" "$(h 4)" '{"findings":[],"error":"missing"}'
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "one missing field does not fail the table"
assert_grep "$T/output" 'procedures: rows=1 sessions=2 unmeasured=1 dates=1' "triaged old field is unknown; gated and error rows are excluded"
assert_eq "$(row_count "$T/findings/$today/procedures.tsv")" "1" "the measured procedure remains"

echo "# bad containers, items and times are skipped without losing valid siblings"
write_finding "$T/findings/2026-11-29" "$(h 5)" '{"findings":[],"procedures":"bad"}'
write_finding "$T/findings/2026-11-28" "$(h 6)" '{"findings":[],"procedures":["bad",{"name":"ok","goal":"g","steps":["a","b"],"times":2,"quote":"q"},{"name":"string-time","goal":"g","steps":["a","b"],"times":"2","quote":"q"},{"name":"negative","goal":"g","steps":["a","b"],"times":-1,"quote":"q"}]}'
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "malformed optional procedure values do not abort"
assert_eq "$(row_count "$T/findings/$today/procedures.tsv")" "2" "only valid procedure objects are emitted"
assert_grep "$T/findings/$today/procedures.tsv" 'ok' "valid sibling stays in the output"

echo "# caps, escaping and the five-row limit keep attacker text inside fixed columns"
write_finding "$T/findings/2026-11-27" "$(h 7)" "$(jq -cn '{findings:[],procedures:[range(0;7) as $i | {name:("task-\($i)"),goal:("g"*180),steps:["a\t\nb","x"*180,"c"],times:1,quote:("q"*240)}]}')"
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "hostile field text is bounded and escaped"
assert_eq "$(awk -F '\t' -v h="$(h 7)" '$2 == h { n++ } END { print n+0 }' "$T/findings/$today/procedures.tsv")" "5" "no more than five procedures per session"
assert_eq "$(awk -F '\t' 'NF != 9 { n++ } END { print n+0 }' "$T/findings/$today/procedures.tsv")" "0" "tabs and newlines cannot forge columns"
assert_eq "$(awk -F '\t' 'length($5)>48 || length($7)>140 || length($8)>800 || length($9)>200 { n++ } END { print n+0 }' "$T/findings/$today/procedures.tsv")" "0" "schema string limits are reapplied"

echo "# malformed JSON is skipped and counted as an unmeasured session"
printf '{bad json' > "$T/findings/$today/$(h 8).json"
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "one malformed findings record does not fail collection"
assert_grep "$T/output" 'unmeasured=2' "the malformed triaged record remains unknown"

echo "# missing dates reduce the measured date count"
rm -rf "$T/findings/2026-11-29" "$T/findings/2026-11-28" "$T/findings/2026-11-27"
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "a missing historical directory is tolerated"
assert_grep "$T/output" 'dates=1' "only existing dated directories are counted"

echo "# manual-prune directories and future dates are ignored"
mkdir -p "$T/findings/manual-prune-2026-11-29" "$T/findings/2026-12-01"
write_finding "$T/findings/manual-prune-2026-11-29" "$(h 9)" '{"findings":[],"procedures":[{"name":"bad","goal":"g","steps":["a","b"],"times":1,"quote":"q"}]}'
write_finding "$T/findings/2026-12-01" "$(h 10)" '{"findings":[],"procedures":[{"name":"future","goal":"g","steps":["a","b"],"times":1,"quote":"q"}]}'
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "untrusted directory names are ignored"
assert_eq "$(grep -c 'future\|bad' "$T/findings/$today/procedures.tsv" || true)" "0" "no non-date or future session leaks into the table"

echo "# an unwritable destination fails without replacing output or leaving a temp"
mkdir -p "$T/blocked-root"
printf 'keep' > "$T/blocked-root/$today"
/bin/bash "$BIN" "$T/blocked-root" "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "1" "output write failure is reported"
assert_eq "$(cat "$T/blocked-root/$today")" "keep" "existing destination survives the failed replacement"
assert_eq "$(find "$T/blocked-root" -name 'procedures.tsv.tmp.*' | wc -l | tr -d ' ')" "0" "failed output leaves no temp"

echo "# stale procedure output is removed before collection"
printf 'stale\n' > "$T/findings/$today/procedures.tsv"
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "fresh output replaces the stale file"
assert_nogrep "$T/findings/$today/procedures.tsv" '^stale$' "stale rows cannot survive"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
