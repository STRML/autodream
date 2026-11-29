#!/bin/bash
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
A="$REPO/adapters/codex/adapter.sh"
M="$REPO/adapters/codex/manifest.json"
F="$REPO/adapters/codex/facts.md"

# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp adcodex

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

[ -x "$A" ] || { printf '  FAIL - adapters/codex/adapter.sh missing or not executable\n'
                 printf '\npassed: 0   failed: 1\n'; exit 1; }
[ -x "$REPO/adapters/codex/stats.sh" ] || { printf '  FAIL - adapters/codex/stats.sh missing or not executable\n'
                                            printf '\npassed: 0   failed: 1\n'; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/codex-test.XXXXXX")
proj="$tmp/work dir"
mkdir -p "$proj"
projreal=$(cd "$proj" && pwd -P)

echo "# codex adapter: manifest and facts"
if jq -e . "$M" >/dev/null 2>&1; then ok "manifest.json is valid JSON"; else no "manifest.json is valid JSON"; fi
assert_eq "$(jq -r .name "$M")" "codex" "manifest name is codex"
assert_eq "$(jq -r '.session_roots_default[0]' "$M")" '$HOME/.codex/sessions' "manifest session_roots_default"
assert_eq "$(jq -r .session_glob "$M")" "*.jsonl" "manifest session_glob"
assert_eq "$(jq -r .engine_bin "$M")" "codex" "manifest engine_bin"
assert_eq "$(jq -r .l1_model "$M")" "gpt-5.4-mini" "manifest l1_model"
assert_eq "$(jq -r .l2_model "$M")" "gpt-5.4" "manifest l2_model"
assert_eq "$(jq -r 'has("writes_memory")' "$M")" "false" "manifest has no writes_memory"
if [ -s "$F" ]; then ok "facts.md exists and is non-empty"; else no "facts.md exists and is non-empty"; fi

S="$tmp/sessions/2026/11/29/rollout-2026-11-29T10-00-00-01a00000-0000-7000-8000-000000000001.jsonl"
mkdir -p "$(dirname "$S")"
{
  jq -cn --arg cwd "$projreal" '{timestamp:"2026-11-29T10:00:00.000Z",type:"session_meta",payload:{id:"01a",cwd:$cwd,source:"exec"}}'
  jq -cn '{timestamp:"2026-11-29T10:00:01.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<permissions instructions>sandbox</permissions instructions>"}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:02.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<environment_context><cwd>/x</cwd></environment_context>"}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:03.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"# AGENTS.md instructions for /x"}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:04.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<INSTRUCTIONS>shared</INSTRUCTIONS>"}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:05.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<collaboration_mode>default</collaboration_mode>"}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:06.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<turn_aborted/>"}]}}'
  jq -cn --arg cwd "$projreal" '{timestamp:"2026-11-29T10:00:10.000Z",type:"turn_context",payload:{cwd:$cwd,model:"gpt-5.4-mini"}}'
  jq -cn '{timestamp:"2026-11-29T10:00:11.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"Please inspect the tests and fix the bug."}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:15.000Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"Looking into it."}]}}'
  jq -cn '{timestamp:"2026-11-29T10:00:20.000Z",type:"response_item",payload:{type:"custom_tool_call",name:"exec",input:"cat /Users/test/.agents/skills/tdd/SKILL.md https://example.com/remote/SKILL.md"}}'
  jq -cn '{timestamp:"2026-11-29T10:00:30.000Z",type:"response_item",payload:{type:"function_call",name:"read_file",arguments:"{\"path\":\"/Users/test/.codex/skills/diagnose/SKILL.md\"}"}}'
  jq -cn '{timestamp:"2026-11-29T10:00:40.000Z",type:"response_item",payload:{type:"function_call",name:"read_file",arguments:"{\"path\":\"/Users/test/.agents/skills/tdd/SKILL.md\"}"}}'
  jq -cn '{timestamp:"2026-11-29T10:00:50.000Z",type:"response_item",payload:{type:"local_shell_call",action:{type:"exec",command:["ls"]}}}'
  jq -cn '{timestamp:"2026-11-29T10:01:00.000Z",type:"response_item",payload:{type:"custom_tool_call",name:"apply_patch",input:"*** Begin Patch\n*** Add File: /Users/test/.codex/skills/my-new-skill/SKILL.md\n+---\n+name: my-new-skill\n+---\n*** End Patch\n"}}'
  jq -cn '{timestamp:"2026-11-29T10:01:10.000Z",type:"response_item",payload:{type:"function_call",name:"read_file",arguments:"{\"path\":\"/Users/test/.codex/skills/my-new-skill/SKILL.md\"}"}}'
  jq -cn --arg cwd "$projreal" '{timestamp:"2026-11-29T10:01:30.000Z",type:"turn_context",payload:{cwd:$cwd,model:"gpt-5.4"}}'
  jq -cn '{timestamp:"2026-11-29T10:02:00.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"Thanks, wrap it up."}]}}'
  jq -cn '{timestamp:"2026-11-29T10:02:30.000Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"All done."}]}}'
} > "$S"

echo "# codex adapter: project"
assert_eq "$("$A" project "$S")" "$projreal" "project resolves session_meta payload.cwd"
S_TOP="$tmp/top.jsonl"
printf '{"cwd":"%s"}\n' "$projreal" > "$S_TOP"
assert_eq "$("$A" project "$S_TOP")" "$projreal" "project falls back to top-level cwd"
S_TC="$tmp/tc.jsonl"
printf '{"type":"turn_context","payload":{"cwd":"%s"}}\n{"cwd":"/tmp"}\n' "$projreal" > "$S_TC"
assert_eq "$("$A" project "$S_TC")" "$projreal" "project prefers turn_context payload.cwd over top-level cwd"
if "$A" project "$tmp/missing.jsonl" >/dev/null 2>&1; then no "project exits nonzero on missing file"; else ok "project exits nonzero on missing file"; fi

echo "# codex adapter: normalize, slim, stats atomic writes"
if "$A" normalize "$S" "$tmp/norm.jsonl" && cmp -s "$S" "$tmp/norm.jsonl"; then ok "normalize copies verbatim"; else no "normalize copies verbatim"; fi
set -- "$tmp"/norm.jsonl.tmp*
if [ -e "$1" ]; then no "normalize left temp behind"; else ok "normalize left no temp"; fi
if "$A" normalize "$tmp/missing.jsonl" "$tmp/bad.jsonl" 2>/dev/null; then no "normalize fails on missing input"; else ok "normalize fails on missing input"; fi
assert_no_file "$tmp/bad.jsonl" "normalize leaves no partial output on failure"

mkdir -p "$tmp/destdir"
for sub in normalize slim stats; do
  if "$A" "$sub" "$S" "$tmp/destdir" >/dev/null 2>&1; then no "$sub refuses directory destination"; else ok "$sub refuses directory destination"; fi
done
if [ -z "$(ls -A "$tmp/destdir" 2>/dev/null)" ]; then ok "no file planted in directory destination"; else no "file planted in directory destination"; fi

if [ "$(id -u)" != "0" ]; then
  ro="$tmp/ro"; mkdir -p "$ro"
  for sub in normalize slim stats; do
    printf 'SENTINEL\n' > "$ro/$sub.out"
    chmod 500 "$ro"
    "$A" "$sub" "$S" "$ro/$sub.out" >/dev/null 2>&1; rrc=$?
    chmod 700 "$ro"
    if [ "$rrc" -ne 0 ] && [ "$(cat "$ro/$sub.out")" = "SENTINEL" ]; then
      ok "$sub fails closed without clobbering existing output on unwritable dir"
    else
      no "$sub failed closed test (rc=$rrc)"
    fi
  done
fi

echo "# codex adapter: stats on full codex session"
SF="$tmp/s1.stats.json"
"$A" stats "$S" "$SF" 2>/dev/null; assert_eq "$?" "0" "stats exits 0"
assert_eq "$(jq -r '.user_message_count' "$SF")" "2" "boilerplate excluded, 2 real user messages counted"
assert_eq "$(jq -r '.turn_count' "$SF")" "4" "turn_count counts 2 real user + 2 assistant messages"
assert_eq "$(jq -r '.tool_call_count' "$SF")" "6" "tool_call_count counts function_call + custom_tool_call + local_shell_call"
assert_eq "$(jq -c '.tools_used' "$SF")" '["apply_patch","exec","local_shell","read_file"]' "tools_used sorted unique with local_shell fallback"
assert_eq "$(jq -c '.models_used' "$SF")" '["gpt-5.4","gpt-5.4-mini"]' "models_used sorted unique from turn_context"
assert_eq "$(jq -r '.duration_minutes' "$SF")" "2.5" "duration_minutes rounded to 0.1"
assert_eq "$(jq -c '.skills_authored' "$SF")" '["my-new-skill"]' "skills_authored captures apply_patch SKILL.md"
assert_eq "$(jq -c '.skills_invoked' "$SF")" '["diagnose","tdd"]' "skills_invoked excludes authored and https URLs"
assert_eq "$(jq -r '.skills_invoked_count' "$SF")" "3" "skills_invoked_count counts total non-authored skill reads"
assert_eq "$(jq -c '.skills_invoked_counts' "$SF")" '{"diagnose":1,"tdd":2}' "skills_invoked_counts tracks per-skill totals"
if jq -e '.transcript_bytes | numbers' "$SF" >/dev/null && jq -e '.transcript_mtime | numbers' "$SF" >/dev/null; then
  ok "transcript_bytes and transcript_mtime are numeric"
else
  no "transcript_bytes and transcript_mtime are numeric"
fi
assert_eq "$(jq -r '.isSidechain' "$SF")" "false" "ordinary exec session has isSidechain false"
assert_eq "$(jq -r '.user_turn_timestamps | length' "$SF")" "2" "user_turn_timestamps has 2 entries"
if [ "$(jq -r '.user_turn_timestamps[0] < .user_turn_timestamps[1]' "$SF")" = "true" ]; then ok "user_turn_timestamps sorted"; else no "user_turn_timestamps sorted"; fi

echo "# codex adapter: stats event_msg fallback and guardian sidechain detection"
SG="$tmp/guardian.jsonl"
{
  jq -cn --arg cwd "$projreal" '{timestamp:"2026-11-29T11:00:00.000Z",type:"session_meta",payload:{id:"g1",cwd:$cwd,source:{subagent:{other:"guardian"}}}}'
  jq -cn '{timestamp:"2026-11-29T11:00:01.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<environment_context>only boilerplate</environment_context>"}]}}'
  jq -cn '{timestamp:"2026-11-29T11:00:02.000Z",type:"event_msg",payload:{type:"user_message",message:"fallback user turn"}}'
  jq -cn '{timestamp:"2026-11-29T11:00:10.000Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:"{\"outcome\":\"allow\"}"}]}}'
} > "$SG"
SGF="$tmp/guardian.stats.json"
"$A" stats "$SG" "$SGF" 2>/dev/null; assert_eq "$?" "0" "guardian stats exits 0"
assert_eq "$(jq -r '.isSidechain' "$SGF")" "true" "subagent object marks isSidechain true"
assert_eq "$(jq -r '.user_message_count' "$SGF")" "1" "event_msg user_message fallback counts 1"
assert_eq "$(jq -r '.turn_count' "$SGF")" "2" "guardian turn_count is 2"

echo "# codex adapter: is-self"
"$A" is-self "$S" >/dev/null 2>&1; assert_eq "$?" "1" "ordinary session returns 1"
"$A" is-self "$tmp/missing.jsonl" >/dev/null 2>&1; assert_eq "$?" "3" "unreadable session returns 3"

SELF1="$tmp/self1.jsonl"
{
  jq -cn '{timestamp:"2026-11-29T12:00:00.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"# AGENTS.md instructions"}]}}'
  jq -cn '{timestamp:"2026-11-29T12:00:01.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<environment_context>ctx</environment_context>"}]}}'
  jq -cn '{timestamp:"2026-11-29T12:00:02.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"Session transcript to analyze (literal absolute path): /tmp/x.jsonl"}]}}'
} > "$SELF1"
"$A" is-self "$SELF1" >/dev/null 2>&1; assert_eq "$?" "0" "is-self detects autodream prompt after boilerplate"

SELF2="$tmp/self2.jsonl"
{
  jq -cn '{timestamp:"2026-11-29T12:00:00.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"<permissions instructions>x</permissions instructions>"}]}}'
  jq -cn '{timestamp:"2026-11-29T12:00:01.000Z",type:"event_msg",payload:{type:"user_message",message:"Findings directory to aggregate (literal absolute path): /tmp/findings"}}'
} > "$SELF2"
"$A" is-self "$SELF2" >/dev/null 2>&1; assert_eq "$?" "0" "is-self detects autodream prompt via event_msg fallback"

SELF3="$tmp/self3.jsonl"
{
  jq -cn '{timestamp:"2026-11-29T12:00:00.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"Help me debug my app"}]}}'
  jq -cn '{timestamp:"2026-11-29T12:00:05.000Z",type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:"Now check SESSION_PATH=/tmp/foo"}]}}'
} > "$SELF3"
"$A" is-self "$SELF3" >/dev/null 2>&1; assert_eq "$?" "1" "is-self inspects only the first real user prompt"

echo "# codex adapter: enumerate"
touch -t 202005011200 "$S"
enum_out=$("$A" enumerate "$tmp/sessions" 2020-05-01 2020-05-02 2>/dev/null | tr '\0' '\n')
if printf '%s\n' "$enum_out" | grep -qxF "$S"; then ok "enumerate returns matching session"; else no "enumerate returns matching session"; fi
enum_miss=$("$A" enumerate "$tmp/sessions" 2020-05-02 2020-05-03 2>/dev/null | tr '\0' '\n')
assert_eq "$enum_miss" "" "enumerate excludes sessions outside date range"

echo "# codex adapter: engine-bin, argv, l1-env, l1-writes"
assert_eq "$(CODEX_BIN=/opt/test/codex "$A" engine-bin)" "/opt/test/codex" "engine-bin honors CODEX_BIN"
fakebin="$tmp/fakebin"; mkdir -p "$fakebin"
printf '#!/bin/sh\nexit 0\n' > "$fakebin/codex"; chmod +x "$fakebin/codex"
assert_eq "$(env -u CODEX_BIN PATH="$fakebin:/usr/bin:/bin" HOME="$tmp/nohome" "$A" engine-bin)" "$fakebin/codex" "engine-bin finds codex on PATH"
assert_eq "$(env -u CODEX_BIN PATH="/usr/bin:/bin" HOME="$tmp/nohome" "$A" engine-bin)" "codex" "engine-bin falls back to codex"

L1=$(CODEX_BIN=/opt/test/codex "$A" l1-argv gpt-5.4-mini | tr '\0' '\n' | tr '\n' '|')
assert_eq "$L1" "/opt/test/codex|exec|--model|gpt-5.4-mini|--ephemeral|--skip-git-repo-check|--dangerously-bypass-approvals-and-sandbox|--color|never|-|" "l1-argv emits exact flags"
"$A" l1-argv >/dev/null 2>&1; assert_eq "$?" "2" "l1-argv requires model"
"$A" l1-argv "" >/dev/null 2>&1; assert_eq "$?" "2" "l1-argv rejects empty model"

TH=$(CODEX_BIN=/opt/test/codex "$A" threads-argv gpt-5.4-mini | tr '\0' '\n' | tr '\n' '|')
assert_eq "$TH" "/opt/test/codex|exec|--model|gpt-5.4-mini|--ephemeral|--skip-git-repo-check|--sandbox|read-only|--color|never|-|" "threads-argv emits exact flags"
WA=$(CODEX_BIN=/opt/test/codex "$A" warmup-argv gpt-5.4-mini | tr '\0' '\n' | tr '\n' '|')
assert_eq "$WA" "$TH" "warmup-argv matches threads-argv"
"$A" threads-argv >/dev/null 2>&1; assert_eq "$?" "2" "threads-argv requires model"
"$A" warmup-argv >/dev/null 2>&1; assert_eq "$?" "2" "warmup-argv requires model"

L2M=$(CODEX_BIN=/opt/test/codex "$A" l2-argv gpt-5.4 | tr '\0' '\n' | tr '\n' '|')
assert_eq "$L2M" "/opt/test/codex|exec|--model|gpt-5.4|--ephemeral|--skip-git-repo-check|--sandbox|read-only|--color|never|-|" "l2-argv passes model when given"
L2N=$(CODEX_BIN=/opt/test/codex "$A" l2-argv | tr '\0' '\n' | tr '\n' '|')
assert_eq "$L2N" "/opt/test/codex|exec|--ephemeral|--skip-git-repo-check|--sandbox|read-only|--color|never|-|" "l2-argv omits --model when absent"

"$A" l1-env > "$tmp/l1env"; assert_eq "$?" "0" "l1-env exits 0"
assert_eq "$(cat "$tmp/l1env")" "" "l1-env prints nothing"

WOUT=$(HOME=/h/user AUTODREAM_L1_WRITES_EXTRA="/extra/a:/extra/b" "$A" l1-writes | tr '\n' '|')
assert_eq "$WOUT" "/h/user/.codex|/extra/a|/extra/b|" "l1-writes lists ~/.codex and extras"
HOME=/h/user AUTODREAM_L1_WRITES_EXTRA="/bad
path" "$A" l1-writes >/dev/null 2>&1; assert_eq "$?" "3" "l1-writes refuses newline in path"

echo "# codex adapter: skills-inventory"
shome="$tmp/skillhome"
mkdir -p "$shome/.codex/skills/alpha" "$shome/.codex/skills/beta" "$shome/.codex/skills/empty" "$shome/.agents/skills/beta" "$shome/.agents/skills/gamma"
: > "$shome/.codex/skills/alpha/SKILL.md"
: > "$shome/.codex/skills/beta/SKILL.md"
: > "$shome/.agents/skills/beta/SKILL.md"
: > "$shome/.agents/skills/gamma/SKILL.md"
INV=$(HOME="$shome" "$A" skills-inventory | tr '\n' '|')
assert_eq "$INV" "alpha|beta|gamma|" "skills-inventory emits unique sorted skill basenames across both roots"

"$A" bogus-cmd >/dev/null 2>&1; assert_eq "$?" "2" "unknown subcommand exits 2"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
