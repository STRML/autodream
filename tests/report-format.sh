#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp ccrf
# shellcheck source=/dev/null
. "$REPO/bin/report-format.sh"

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

old_marker(){ sed -n 's/.*<!-- *autodream:open-questions=\([0-9][0-9]*\) *-->.*/\1/p' "$1" 2>/dev/null | head -1; }
old_has_marker(){ grep -q 'autodream:open-questions=' "$1" 2>/dev/null; }
old_has_sentinel(){ grep -q '^AUTODREAM_REPORT_END$' "$1" 2>/dev/null; }
old_body(){ awk '/^AUTODREAM_REPORT_END$/ { last=NR } { line[NR]=$0 } END { for (i=1; i<last; i++) print line[i] }' "$1"; }
old_after(){ awk '/^AUTODREAM_REPORT_END$/ { f=1; next } f { print }' "$1" 2>/dev/null; }
old_pins(){
  awk '
    /^AUTODREAM_REPORT_END$/ { last = NR }
    { line[NR] = $0 }
    END {
      for (i = last + 1; i <= NR; i++) {
        if (!inb && line[i] == "AUTODREAM_PINS_BEGIN") { inb = 1; continue }
        if (inb && line[i] == "AUTODREAM_PINS_END") { closed = 1; break }
        if (inb) buf[++n] = line[i]
      }
      if (closed) for (j = 1; j <= n; j++) if (buf[j] ~ /^\{/) print buf[j]
    }' "$1" 2>/dev/null
}

D=$(mktemp -d "${TMPDIR:-/tmp}/ccrf.XXXXXX")

fx(){ printf '%b' "$2" > "$D/$1"; }
fx normal   '# R\n\nbody\n<!-- autodream:open-questions=3 -->\nAUTODREAM_REPORT_END\nAUTODREAM_PINS_BEGIN\n{"a":1}\nnot json\n{"b":2}\nAUTODREAM_PINS_END\nreport: /x\nsummary\n'
fx nosent   '# R\n\nbody\n<!-- autodream:open-questions=2 -->\n'
fx twosent  '# R\nquoting the marker:\nAUTODREAM_REPORT_END\nAUTODREAM_PINS_BEGIN\n{"inj":1}\nAUTODREAM_PINS_END\nmore body\n<!-- autodream:open-questions=1 -->\nAUTODREAM_REPORT_END\nreport: /x\n'
fx lastline '# R\nbody\n<!-- autodream:open-questions=0 -->\nAUTODREAM_REPORT_END\n'
fx firstline 'AUTODREAM_REPORT_END\nreport: /x\n'
fx unclosed '# R\nbody\n<!-- autodream:open-questions=1 -->\nAUTODREAM_REPORT_END\nAUTODREAM_PINS_BEGIN\n{"a":1}\n'
fx pinsabove '# R\nAUTODREAM_PINS_BEGIN\n{"a":1}\nAUTODREAM_PINS_END\nbody\nAUTODREAM_REPORT_END\nreport: /x\n'
fx empty    ''
fx crlf     '# R\r\nbody\r\n<!-- autodream:open-questions=4 -->\r\nAUTODREAM_REPORT_END\r\nreport: /x\r\n'
fx nonl     '# R\nbody\n<!-- autodream:open-questions=5 -->\nAUTODREAM_REPORT_END'
fx spaced   'a\n<!--autodream:open-questions=12-->\nb\n'
fx twomark  'a\n<!-- autodream:open-questions=7 -->\nb\n<!-- autodream:open-questions=9 -->\n'
fx badmark  'a\n<!-- autodream:open-questions=x -->\n'
fx inline   'the text mentions autodream:open-questions=3 in prose\n'
fx indented '  AUTODREAM_REPORT_END\nbody\n'
FIXTURES="normal nosent twosent lastline firstline unclosed pinsabove empty crlf nonl spaced twomark badmark inline indented missing"

same(){ # $1=helper $2=reference
  local f out_new out_old
  for f in $FIXTURES; do
    out_new=$("$1" "$D/$f" 2>/dev/null; echo "rc=$?"); out_old=$("$2" "$D/$f" 2>/dev/null; echo "rc=$?")
    if [ "$out_new" = "$out_old" ]; then ok "$1 matches the old code on $f"
    else no "$1 differs from the old code on $f (new [$out_new] old [$out_old])"; fi
  done
}

echo "# the marker count (strict: digits inside the comment)"
same report_marker_count old_marker
assert_eq "$(report_marker_count "$D/twomark")" "7" "the first marker wins"
assert_eq "$(report_marker_count "$D/spaced")" "12" "no spaces needed inside the comment"
assert_eq "$(report_marker_count "$D/badmark")" "" "a non-numeric marker is no marker"
assert_eq "$(report_marker_count "$D/inline")" "" "prose that mentions the key is no marker"

echo "# the marker presence (loose: any line holding the key)"
same report_has_marker old_has_marker
report_has_marker "$D/badmark"; assert_eq "$?" "0" "the loose check accepts what the strict one rejects, on purpose"
report_has_marker "$D/empty"; assert_eq "$?" "1" "an empty report has none"

echo "# the sentinel"
same report_has_sentinel old_has_sentinel
report_has_sentinel "$D/indented"; assert_eq "$?" "1" "an indented sentinel is not one"
report_has_sentinel "$D/crlf"; assert_eq "$?" "1" "a CRLF sentinel is not one"

echo "# the questions block: BEGIN before END, both on lines of their own"
fx qblock    '# R\nAUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — a?\n<!-- autodream:open-questions=1 -->\nAUTODREAM_QUESTIONS_END\n## Triage decisions\n'
fx qunclosed '# R\nAUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — a?\n'
fx qreversed '# R\nAUTODREAM_QUESTIONS_END\n## Open questions for the user\n1. **Q** — a?\nAUTODREAM_QUESTIONS_BEGIN\n'
fx qabsent   '# R\n## Open questions for the user\n1. **Q** — a?\n'
fx qindented '# R\n  AUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — a?\n  AUTODREAM_QUESTIONS_END\n'
report_has_questions_block "$D/qblock";    assert_eq "$?" "0" "a closed block is a block"
report_has_questions_block "$D/qunclosed"; assert_eq "$?" "1" "a block cut off before its END is not one"
report_has_questions_block "$D/qreversed"; assert_eq "$?" "1" "END before BEGIN is not a block"
report_has_questions_block "$D/qabsent";   assert_eq "$?" "1" "no block reads as none"
report_has_questions_block "$D/qindented"; assert_eq "$?" "1" "an indented sentinel is not one"

echo "# report_questions: the block when there is one, the legacy heading otherwise"
assert_eq "$(report_questions "$D/qblock")" "$(printf '## Open questions for the user\n1. **Q** — a?\n<!-- autodream:open-questions=1 -->')" "a block is returned without its sentinels"
assert_eq "$(report_questions "$D/qreversed" | head -1)" "1. **Q** — a?" "an unusable block falls back to the heading read"
assert_eq "$(report_questions "$D/qabsent" | head -1)" "1. **Q** — a?" "a pre-block report is read the old way"
assert_eq "$(report_questions "$D/empty")" "" "a report with neither yields nothing"
fx qboth    '# R\n## Open questions for the user\nLEGACY-BODY\n\nAUTODREAM_QUESTIONS_BEGIN\nBLOCK-BODY\nAUTODREAM_QUESTIONS_END\n'
assert_eq "$(report_questions "$D/qboth")" "BLOCK-BODY" "the block wins over a heading-shaped body"

echo "# the block reader takes the LAST end sentinel, so a quoted one cannot cut it short"
fx qquoted '# R\nAUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — which end?\n```\nAUTODREAM_QUESTIONS_END\n```\n   - still question 1.\n2. **R** — and this?\nAUTODREAM_QUESTIONS_END\n'
assert_eq "$(report_questions "$D/qquoted" | tail -1)" "2. **R** — and this?" "a sentinel quoted in the block does not end it"
assert_eq "$(report_questions "$D/qquoted" | grep -c 'still question 1')" "1" "text after the quoted sentinel is kept"
report_has_questions_block "$D/qquoted"; assert_eq "$?" "0" "a quoted sentinel still leaves a closed block"

echo "# the legacy fallback is fence-aware: a heading in a code example does not end the section"
fx qlegacyfence '# R\n## Open questions for the user\n1. **Q** — fence?\n```bash\n## example heading\n```\n   - AFTER-FENCE context.\n2. **R** — second.\n<!-- autodream:open-questions=2 -->\n'
assert_eq "$(report_questions "$D/qlegacyfence" | grep -c 'AFTER-FENCE')" "1" "a fenced heading does not end the legacy section"
assert_eq "$(report_questions "$D/qlegacyfence" | grep -c '^2\.')" "1" "the next legacy question is kept"

echo "# report_finishes: one predicate for the live gate, the sweep and the pins"
fx fdate     '# R\nAUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — a?\n<!-- autodream:open-questions=1 -->\nAUTODREAM_QUESTIONS_END\n'
fx fmarker   '# R\n<!-- autodream:open-questions=1 -->\nAUTODREAM_QUESTIONS_BEGIN\n## Open questions for the user\n1. **Q** — a?\n'
report_finishes "$D/fdate" 2026-10-27;   assert_eq "$?" "0" "a report with the block finishes its date"
report_finishes "$D/fmarker" 2026-10-27; assert_eq "$?" "1" "a marker alone does not, after the epoch"
report_finishes "$D/fmarker" 2020-01-02; assert_eq "$?" "0" "before the epoch a marker is enough"
report_finishes "$D/fmarker";            assert_eq "$?" "0" "no date given: the file-level check only"
report_finishes "$D/empty" 2020-01-02;   assert_eq "$?" "1" "an empty file never finishes a date"

echo "# report_incomplete_cause: why a report did not finish, in a phrase the retry log can quote"
fx cprose   '# R\n\nbody\n\nShould .claude in .adapters-rejected be cleaned up?\n'
fx cprosebl '# R\n\nbody\n\n- Should we clean up?\n\n\n'
fx cplain   '# R\n\nbody with no question at all.\n'
fx cmarkonly '# R\n\nbody\n<!-- autodream:open-questions=1 -->\n'
assert_eq "$(report_incomplete_cause "$D/cprose")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "no marker and a prose question at the end is named as such"
assert_eq "$(report_incomplete_cause "$D/cprosebl")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "trailing blank lines and a bullet do not hide it"
assert_eq "$(report_incomplete_cause "$D/cplain")" "no open-questions marker and no AUTODREAM_QUESTIONS_BEGIN/END block" "no marker and no question is the plain case"
assert_eq "$(report_incomplete_cause "$D/cmarkonly")" "an open-questions marker but no AUTODREAM_QUESTIONS_BEGIN/END block" "a marker without the block is named too"
assert_eq "$(report_incomplete_cause "$D/fdate")" "" "a report with the block has no cause to name"
fx cprosers '# R\n\nbody\n\nShould we clean up?\n<!-- autodream:remote-short=studio -->\n'
assert_eq "$(report_incomplete_cause "$D/cprosers")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "a trailing remote-short record does not hide the prose question"
fx cwide    "# R\n\n$(printf 'x%.0s' $(seq 1 100))\n\n"
fx cctl     '# R\n\nbody\tends\033[31m here?\n'
assert_eq "$(report_last_line_excerpt "$D/cprose")" "Should .claude in .adapters-rejected be cleaned up?" "the excerpt is the last non-blank line"
assert_eq "$(printf '%s' "$(report_last_line_excerpt "$D/cwide")" | wc -c | tr -d ' ')" "80" "and is cut at 80 characters"
assert_eq "$(report_last_line_excerpt "$D/cprosers")" "Should we clean up?" "it skips the remote-short record, as the cause does"
assert_eq "$(report_last_line_excerpt "$D/cctl")" "bodyends[31m here?" "control characters are dropped, so a capture cannot forge a log line"

UTF8_LOCALE=$(locale -a 2>/dev/null | grep -i -m1 -E '^(en_US|C)\.utf-?8$')
fx cbad     '# R\n\nbody \377\376 and then\nShould we clean up?\n'
fx cmb      "# R\n\n$(printf 'x%.0s' $(seq 1 79))$(printf '\303\251%.0s' 1 2 3 4 5)\n"
fx ctrail   "# R\n\nbody\n\nShould we clean up?\nreport: $D/ctrail\nsummary one\nsummary two\nsummary three\n"
fx ctraildt '# R\n\nbody\n\nShould we clean up?\nreport: /tmp/f/dropped-threads.md\nsummary one\nsummary two\nsummary three\n'
fx cquotedabs '# R\n\nreport: /quoted/path\nShould we clean up?\n'
fx cquoted  '# R\n\nreport: /tmp/dreams/x.md\nl1\nl2\nl3\nl4\nShould we clean up?\n'
fx csent    '# R\n\nquoted:\nAUTODREAM_REPORT_END\nreport: quoted input\n\nShould we clean up?\n'
fx cstray   "# R\n\nx$(printf '\\200%.0s' $(seq 1 1000))\n"
if [ -n "$UTF8_LOCALE" ]; then
  assert_eq "$(LC_ALL=$UTF8_LOCALE report_last_line_excerpt "$D/cbad")" "Should we clean up?" "invalid UTF-8 earlier in the capture does not blank the last line"
  assert_eq "$(LC_ALL=$UTF8_LOCALE report_incomplete_cause "$D/cbad")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "and the prose question is still named"
fi
assert_eq "$(LC_ALL=C report_last_line_excerpt "$D/cmb")" "$(printf 'x%.0s' $(seq 1 79))$(printf '\303\251')" "the cut keeps a multibyte character whole, 80 characters in any locale"
assert_eq "$(report_last_line_excerpt "$D/ctrail")" "Should we clean up?" "trailing report: and summary lines do not hide the last body line"
assert_eq "$(report_incomplete_cause "$D/ctrail")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "so the prose question is named when the sentinel is missing"
assert_eq "$(report_last_line_excerpt "$D/csent")" "Should we clean up?" "a quoted sentinel or report: line in the body hides nothing after it"
assert_eq "$(report_last_line_excerpt "$D/ctraildt")" "Should we clean up?" "a dropped-threads trailer needs no special case"
fx cquoteddt '# R\n\nreport: /quoted/dropped-threads.md\nShould we clean up?\n'
assert_eq "$(report_last_line_excerpt "$D/cquoteddt")" "Should we clean up?" "a quoted dropped-threads path is body text"
assert_eq "$(report_last_line_excerpt "$D/cquotedabs")" "Should we clean up?" "a quoted absolute report: line near the end is body text, not the trailer"
assert_eq "$(report_last_line_excerpt "$D/cquoted")" "Should we clean up?" "an absolute report: line quoted high in the body is not the trailer"
fx cqexact  '# R\n\nbody\n\nreport: /real/dropped-threads.md\nShould we clean up?\n'
assert_eq "$(report_last_line_excerpt "$D/cqexact")" "Should we clean up?" "a quoted trailer line, exact path and all, hides nothing"
fx cq6      '# R\n\nShould we clean up?\nl1\nl2\nl3\nl4\nl5\n'
assert_eq "$(report_incomplete_cause "$D/cq6")" "no open-questions marker and no AUTODREAM_QUESTIONS_BEGIN/END block" "a question 6th from the end is outside the window"
assert_eq "$(report_last_line_excerpt "$D/cq6")" "l5" "and the excerpt falls back to the last line"
fx cq5      '# R\n\nShould we clean up?\nl2\nl3\nl4\nl5\n'
assert_eq "$(report_last_line_excerpt "$D/cq5")" "Should we clean up?" "a question 5th from the end is inside it"
fx ccrlf    '# R\r\n\r\nShould we clean up?\r\n'
assert_eq "$(report_last_line_excerpt "$D/ccrlf")" "Should we clean up?" "a CRLF capture keeps its question"
assert_eq "$(report_incomplete_cause "$D/ccrlf")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "and is named as one"
fx cbold    '# R\n\n**Should we clean up?**\n'
assert_eq "$(report_incomplete_cause "$D/cbold")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "closing bold markdown does not hide it"
fx cquote   '# R\n\n(Should we clean up?)"\n'
assert_eq "$(report_incomplete_cause "$D/cquote")" "no open-questions marker, and the report carries a question written as prose near its end, outside an AUTODREAM_QUESTIONS_BEGIN/END block" "nor do a closing parenthesis and quote"
fx ctrailrs 'Q\n\nShould we clean up?\nreport: /x/y.md\ns1\ns2\ns3\n<!-- autodream:remote-short=studio -->\n'
assert_eq "$(report_last_line_excerpt "$D/ctrailrs")" "Should we clean up?" "the remote-short record takes no slot in the window"
fx crsonly  '# R\n\nbody\n<!-- autodream:remote-short=studio -->\n'
assert_eq "$(report_last_line_excerpt "$D/crsonly")" "body" "a remote-short record alone is skipped, the line before it is the last line"
assert_eq "$(report_last_line_excerpt "$D/empty")" "" "an empty capture has an empty excerpt"
fx ctrailcr 'Q\r\n\r\nShould we clean up?\r\nreport: /x/y.md\r\ns1\r\ns2\r\ns3\r\n<!-- autodream:remote-short=studio -->\r\n'
assert_eq "$(report_last_line_excerpt "$D/ctrailcr")" "Should we clean up?" "a CRLF remote-short record takes no slot either"
fx crscr    '# R\r\n\r\nbody\r\n<!-- autodream:remote-short=studio -->\r\n'
assert_eq "$(report_last_line_excerpt "$D/crscr")" "body" "and is skipped when it is the last line"
fx cff      "# R\n\nx$(printf '\377\200\200\200%.0s' $(seq 1 100))\n"
assert_eq "$(LC_ALL=C report_last_line_excerpt "$D/cff" | wc -c | tr -d ' ')" "81" "an invalid lead byte opens no continuation allowance"
assert_eq "$(LC_ALL=C report_last_line_excerpt "$D/cstray" | wc -c | tr -d ' ')" "81" "stray continuation bytes count as characters, so the excerpt stays at 80 (plus the newline)"

fx cbadall  '# R\n\nbad \377\376 bytes\n## Open questions\n- one\n- two\nAUTODREAM_QUESTIONS_BEGIN\n1. **Q** a?\nAUTODREAM_QUESTIONS_END\n<!-- autodream:open-questions=2 -->\nAUTODREAM_REPORT_END\nAUTODREAM_PINS_BEGIN\n{"project":"p"}\nAUTODREAM_PINS_END\nreport: x\n'
if [ -n "$UTF8_LOCALE" ]; then
  export LC_ALL=$UTF8_LOCALE
  assert_eq "$(report_marker_count "$D/cbadall")" "2" "the marker count survives invalid UTF-8 under a UTF-8 locale"
  assert_eq "$(report_open_questions "$D/cbadall")" "2" "so does the open-questions count that reads it"
  assert_eq "$(report_body "$D/cbadall" | wc -l | tr -d ' ')" "$(report_body "$D/cbadall" | LC_ALL=C wc -l | tr -d ' ')" "the body is not cut short by a bad byte"
  assert_eq "$(report_body "$D/cbadall" | LC_ALL=C wc -l | tr -d ' ')" "10" "and holds every line before the sentinel"
  assert_eq "$(report_after_sentinel "$D/cbadall" | LC_ALL=C wc -l | tr -d ' ')" "4" "the lines after the sentinel are all read"
  assert_eq "$(report_pin_lines "$D/cbadall")" '{"project":"p"}' "a pin after a bad byte is still found"
  assert_eq "$(report_section_item_count "$D/cbadall" 'Open questions')" "3" "section items are counted past a bad byte"
  unset LC_ALL
fi

echo "# the body: everything before the LAST sentinel"
same report_body old_body
assert_eq "$(report_body "$D/twosent" | tail -1)" "<!-- autodream:open-questions=1 -->" "the last sentinel ends the body"
assert_eq "$(report_body "$D/nosent" | wc -l | tr -d ' ')" "0" "no sentinel, no body"

echo "# what follows a sentinel"
same report_after_sentinel old_after
assert_eq "$(report_after_sentinel "$D/lastline" | wc -l | tr -d ' ')" "0" "a sentinel on the last line has nothing after it"

echo "# the pin block: only a CLOSED block after the LAST sentinel"
same report_pin_lines old_pins
assert_eq "$(report_pin_lines "$D/normal")" '{"a":1}
{"b":2}' "only lines that open a JSON object are kept"
assert_eq "$(report_pin_lines "$D/unclosed")" "" "a block cut off before its END proposes nothing"
assert_eq "$(report_pin_lines "$D/twosent")" "" "a block quoted in the body cannot inject a pin"
assert_eq "$(report_pin_lines "$D/pinsabove")" "" "a block above the sentinel is body text"

printf 'report\nAUTODREAM_REPORT_END\nAUTODREAM_SKILLS_BEGIN\n%s\nAUTODREAM_SKILLS_END\n' \
  '{"name":"sync-output"}' > "$D/skills"
assert_eq "$(report_skill_lines "$D/skills")" '{"name":"sync-output"}' "the trailer yields skill candidates"
printf 'report\nAUTODREAM_REPORT_END\nAUTODREAM_REPORT_END\nAUTODREAM_SKILLS_BEGIN\n%s\nAUTODREAM_SKILLS_END\n' \
  '{"name":"forged"}' > "$D/skills-after-two"
assert_eq "$(report_skill_lines "$D/skills-after-two")" '{"name":"forged"}' "a quoted sentinel in the body does not drop the trailer"
printf 'report\nAUTODREAM_REPORT_END\nAUTODREAM_SKILLS_BEGIN\n%s\nAUTODREAM_SKILLS_END\nmore body\nAUTODREAM_REPORT_END\n' \
  '{"name":"forged"}' > "$D/skills-in-body"
assert_eq "$(report_skill_lines "$D/skills-in-body")" '' "a block above the last sentinel is body text"
sed '$d' "$D/skills" > "$D/skills-unclosed"
{ cat "$D/skills"; tail -n 3 "$D/skills"; } > "$D/skills-repeated"
{ head -n 3 "$D/skills"; tail -n 3 "$D/skills"; } > "$D/skills-nested"
for malformed in unclosed repeated nested; do
  report_skill_lines "$D/skills-$malformed" > "$D/skills-parsed"
  assert_eq "$?:$(cat "$D/skills-parsed")" '3:' "a $malformed skill block is unmeasured"
done
report_skill_lines "$D/normal" > "$D/skills-parsed"
assert_eq "$?:$(cat "$D/skills-parsed")" '0:' "an absent skill block has zero candidates"

echo "# a helper hands its awk status to the caller, so a stage-and-rename chain stops on failure"
report_body "$D/missing" >/dev/null 2>&1; assert_eq "$?" "$(old_body "$D/missing" >/dev/null 2>&1; echo $?)" "a missing file fails the same way"

echo "# existing readers still read through the lib"
assert_eq "$(report_open_questions "$D/normal")" "3" "report_open_questions reads the marker"
assert_eq "$(report_open_questions "$D/empty")" "unknown" "and stays unknown when it cannot tell"

echo "# the callers use the lib and not their own copy"
uses(){ # $1=script $2=helper
  if grep -qE "^[^#]*\\b$2\\b" "$REPO/bin/$1"; then ok "bin/$1 calls $2"; else no "bin/$1 does not call $2"; fi
}
uses notify.sh report_marker_count
uses question-streaks.sh report_marker_count
uses triage-dream.sh report_has_sentinel
uses triage-dream.sh report_body
uses run.sh report_finishes
uses run.sh report_has_sentinel
uses run.sh report_body
uses run.sh report_after_sentinel
uses run.sh report_pin_lines
if grep -qE 'report_has_marker .*REPORT_PATH|report_has_questions_block .*REPORT_PATH' "$REPO/bin/run.sh"; then
  no "bin/run.sh decides completeness outside report_finishes"
else ok "bin/run.sh decides completeness only through report_finishes"; fi
for f in notify.sh question-streaks.sh triage-dream.sh run.sh; do
  # shellcheck disable=SC2016 # the dollar signs are literal: the regex matches the script's own source line
  if grep -qE '^[[:space:]]*\. "\$(_rf|_lib)"' "$REPO/bin/$f" && grep -q 'report-format\.sh' "$REPO/bin/$f"; then ok "bin/$f sources report-format.sh"; else no "bin/$f does not source report-format.sh"; fi
done
inline=$(grep -nE "autodream:open-questions=|\\^AUTODREAM_REPORT_END" "$REPO"/bin/*.sh | grep -v 'bin/report-format.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -E "grep|sed|awk" || true)
assert_eq "$inline" "" "no other script reads the marker or the sentinel with its own grep, sed or awk"

echo "# a missing lib is loud, and costs the documented exit codes nothing"
BARE="$D/bare"; mkdir -p "$BARE"
cp "$REPO/bin/question-streaks.sh" "$REPO/bin/notify.sh" "$REPO/bin/portable.sh" "$REPO/bin/lib-install-dir.sh" "$BARE/"
printf '# R\n<!-- autodream:open-questions=1 -->\n' > "$D/r.md"
out=$(AUTODREAM_DIR="$D/ad" bash "$BARE/question-streaks.sh" update "$D/r.md" 2>&1); rc=$?
assert_eq "$rc" "0" "question-streaks.sh update still exits 0 without the lib"
case "$out" in *"report-format.sh not found"*) ok "and says the lib is missing" ;; *) no "update said nothing about the missing lib ($out)" ;; esac
AUTODREAM_DIR="$D/ad" bash "$BARE/question-streaks.sh" status >/dev/null 2>&1; assert_eq "$?" "1" "any other command fails"
out=$(AUTODREAM_DIR="$D/ad" bash "$BARE/notify.sh" "$D/r.md" 2>&1); rc=$?
assert_eq "$rc" "1" "notify.sh fails without the lib"
case "$out" in *"report-format.sh not found"*) ok "and says why" ;; *) no "notify.sh said nothing about the missing lib ($out)" ;; esac

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
