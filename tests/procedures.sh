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
  grep -qs '^rollup_rows: ' "$dir/run-stats.txt" || printf 'rollup_rows: 1\n' >> "$dir/run-stats.txt"
  printf '%s\n' "$json" > "$dir/$hash.json"
  printf '%s\ttriaged\tp\tclaude\tfalse\tfalse\t\t\t\t\t\t\t\t\t\t\t\t\t\tno\n' "$hash" >> "$dir/rollup.tsv"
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
assert_eq "$(awk -F '\t' 'NF != 10 { n++ } END { print n+0 }' "$T/findings/$today/procedures.tsv")" "0" "tabs and newlines cannot forge columns"
assert_eq "$(awk -F '\t' 'length($6)>48 || length($8)>140 || length($9)>800 || length($10)>200 { n++ } END { print n+0 }' "$T/findings/$today/procedures.tsv")" "0" "schema string limits are reapplied"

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

if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$T/ro/$today" && chmod 555 "$T/ro/$today"
  /bin/bash "$BIN" "$T/ro" "$today" > "$T/output" 2> "$T/err"; rc=$?
  chmod 755 "$T/ro/$today"
  assert_eq "$rc" "1" "an unwritable directory is reported"
  assert_eq "$(ls -A "$T/ro/$today")" "" "and holds no partial file"
fi
assert_eq "$(/bin/bash "$BIN" "$T/findings" "$today" 08 > "$T/output" 2>&1; echo $?)" "0" "a leading zero is a decimal day count"

echo "# stale procedure output is removed before collection"
printf 'stale\n' > "$T/findings/$today/procedures.tsv"
run_procedures "$today" > "$T/output" 2> "$T/err"; rc=$?
assert_eq "$rc" "0" "fresh output replaces the stale file"
assert_nogrep "$T/findings/$today/procedures.tsv" '^stale$' "stale rows cannot survive"

echo "# rollup facts of the row's own date: parent joined, eval sandbox and advisor rows dropped"
rm -rf "$T/findings"
past="$T/findings/2026-11-27"
one='{"findings":[],"procedures":[{"name":"sync-db","goal":"g","steps":["a","b"],"times":1,"quote":"q"}]}'
for n in 21 22 23 24; do write_finding "$past" "$(h $n)" "$one"; done
mkdir -p "$T/findings/$today"
printf 'rollup_rows: 1\n' > "$past/run-stats.txt"
row(){ printf '%s\ttriaged\tp\tclaude\tfalse\t%s\t%s\t\t\t\t\t\t\t\t\t\t\t\t\t%s\n' "$1" "$2" "$3" "$4"; }
{ row "$(h 21)" false "" no; row "$(h 22)" false "$(h 21)" no; row "$(h 23)" true "" no; row "$(h 24)" false "" yes; } > "$past/rollup.tsv"
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_grep "$T/output" 'rows=2 sessions=2' "advisor and eval-sandbox sessions are dropped"
assert_grep "$T/output" 'dates=2 unfiltered=1' "a date without a rollup is named unfiltered"
printf '%s\n' "$one" > "$T/findings/$today/$(h 25).json"
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_grep "$T/output" 'rows=2 sessions=3 unmeasured=1' "a report day without a rollup is unmeasured, not zero"
rm "$T/findings/$today/$(h 25).json"
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_eq "$(awk -F '\t' -v h="$(h 22)" '$2 == h { print $5 }' "$T/findings/$today/procedures.tsv")" "$(h 21)" "a past worker carries its parent"

echo "# the cap counts valid items only, and a partial chunked session is unmeasured but keeps its rows"
write_finding "$T/findings/$today" "$(h 31)" "$(jq -cn '{findings:[],procedures:([range(0;5)|{}] + [{name:"late-valid",goal:"g",steps:["a","b"],times:1,quote:"q"}])}')"
write_finding "$T/findings/$today" "$(h 32)" '{"findings":[],"procedures_partial":true,"procedures":[{"name":"kept-row","goal":"g","steps":["a","b"],"times":1,"quote":"q"}]}'
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_grep "$T/findings/$today/procedures.tsv" 'late-valid' "a valid item after five invalid ones survives"
assert_grep "$T/findings/$today/procedures.tsv" 'kept-row' "a partial session keeps its rows"
assert_grep "$T/output" 'unmeasured=1' "and is counted as unmeasured"

echo "# a session absent from its day rollup contributes nothing and is unmeasured"
rm -rf "$T/findings/2026-11-26"
write_finding "$T/findings/2026-11-26" "$(h 41)" "$one"
printf '%s\n' "$one" > "$T/findings/2026-11-26/$(h 42).json"
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_eq "$(awk -F '\t' -v h="$(h 42)" '$2 == h' "$T/findings/$today/procedures.tsv" | wc -l | tr -d ' ')" "0" "the unlisted session has no rows"
assert_grep "$T/output" 'window_unmeasured=2' "and counts as unmeasured in the window"
rm -rf "$T/findings/2026-11-26"
run_procedures "$today" > "$T/output" 2> "$T/err"

echo "# unknown facts, slimmed sessions, bad containers and blank text never become evidence"
rm -rf "$T/findings/2026-11-25"
window_of(){ sed -n 's/.*window_unmeasured=\([0-9]*\).*/\1/p' "$T/output"; }
run_procedures "$today" > "$T/output" 2> "$T/err"; before=$(window_of)
past2="$T/findings/2026-11-25"
write_finding "$past2" "$(h 51)" "$one"
write_finding "$past2" "$(h 52)" "$one"
write_finding "$past2" "$(h 53)" '{"findings":"bad"}'
write_finding "$past2" "$(h 54)" '{"findings":[],"procedures":[{"name":"blank-text","goal":"  ","steps":["a","b"],"times":3,"quote":"q"}]}'
printf '%s\ttriaged\tp\tclaude\tfalse\t\n' "$(h 55)" >> "$past2/rollup.tsv"
printf '%s\n' "$one" > "$past2/$(h 55).json"
printf '%s\n' "$(h 52)" > "$past2/l1-slimmed.txt"
run_procedures "$today" > "$T/output" 2> "$T/err"
rows_of(){ awk -F '\t' -v h="$1" '$2 == h' "$T/findings/$today/procedures.tsv" | wc -l | tr -d ' '; }
assert_eq "$(rows_of "$(h 51)")$(rows_of "$(h 52)")$(rows_of "$(h 54)")$(rows_of "$(h 55)")" "1100" "only rows with known facts and real text are evidence"
assert_eq "$(( $(window_of) - before ))" "3" "a slimmed, a malformed and an unknown session are unmeasured"
rm -rf "$past2"
run_procedures "$today" > "$T/output" 2> "$T/err"

if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$T/lock/2026-11-24" "$T/lock/$today"; printf 'x\n' > "$T/lock/2026-11-24/rollup.tsv"; printf 'rollup_rows: 1\n' > "$T/lock/2026-11-24/run-stats.txt"
  printf '%s\n' "$one" > "$T/lock/2026-11-24/$(h 61).json"; chmod 000 "$T/lock/2026-11-24/$(h 61).json"
  /bin/bash "$BIN" "$T/lock" "$today" > "$T/output" 2> "$T/err"; rc=$?
  chmod 644 "$T/lock/2026-11-24/$(h 61).json"
  assert_eq "$rc" "1" "an unreadable finding fails the collection"
fi

echo "# a past day whose rollup failed contributes no rows"
past3="$T/findings/2026-11-23"
write_finding "$past3" "$(h 71)" "$one"
printf 'rollup: failed\n' > "$past3/run-stats.txt"
run_procedures "$today" > "$T/output" 2> "$T/err"
assert_eq "$(rows_of "$(h 71)")" "0" "an old rollup is not trusted after a failed rebuild"
rm -rf "$past3"

if [ "$(id -u)" -ne 0 ]; then
  past4="$T/findings/2026-11-23"
  write_finding "$past4" "$(h 72)" "$one"
  printf 'x\n' > "$past4/l1-slimmed.txt"; chmod 000 "$past4/l1-slimmed.txt"
  /bin/bash "$BIN" "$T/findings" "$today" > "$T/output" 2> "$T/err"; rc=$?
  chmod 644 "$past4/l1-slimmed.txt"
  assert_eq "$rc" "1" "an unreadable slim ledger fails the collection"
  rm -rf "$past4"
fi
run_procedures "$today" > "$T/output" 2> "$T/err"

echo "# a citation to a past session in the procedure table resolves"
printf '## Top patterns\nwrong %s\nunknown %s\n## Skill candidates\nevidence %s\n' "$(h 22)" "$(h 99)" "$(h 21)" > "$T/report.md"
/bin/bash "$REPO/bin/citation-check.sh" "$T/report.md" "$T/findings/$today" > "$T/cite" 2>&1
assert_grep "$T/cite" 'citations_unresolved: 2' "a past hash resolves only in the skill candidates"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
