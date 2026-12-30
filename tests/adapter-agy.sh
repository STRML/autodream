#!/bin/bash
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
A="$REPO/adapters/agy/adapter.sh"

# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp adagy

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

assert_rc(){
  if [ "$1" = "$2" ]; then ok "$3"; else no "$3 (exit $1, want $2)"; fi
}

[ -x "$A" ] || {
  printf '  FAIL - adapters/agy/adapter.sh missing or not executable\n'
  printf '\npassed: 0   failed: 1\n'
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/adagy.XXXXXX")

echo "# manifest & adapter discovery"
jq -e . "$REPO/adapters/agy/manifest.json" >/dev/null 2>&1; assert_rc "$?" 0 "manifest.json is valid JSON"
assert_eq "$(jq -r .name "$REPO/adapters/agy/manifest.json")" "agy" "manifest name is agy"
assert_eq "$(jq -r 'has("writes_memory")' "$REPO/adapters/agy/manifest.json")" "false" "manifest has no writes_memory"
assert_eq "$(jq -r .l1_model "$REPO/adapters/agy/manifest.json")" "gemini-helium-high" "manifest l1_model"
assert_eq "$(jq -r .l2_model "$REPO/adapters/agy/manifest.json")" "gemini-4-neon-high" "manifest l2_model"
assert_file "$REPO/adapters/agy/facts.md" "facts.md exists"
if (
  export ADAPTERS_ROOT="$REPO/adapters"
  # shellcheck source=/dev/null
  . "$REPO/bin/adapters.sh"
  adapters_list | grep -qxF "agy"
); then
  ok "adapters_list includes agy"
else
  no "adapters_list includes agy"
fi

echo "# project: inline cwd and SQLite conversation_summaries.db lookup"
proj="$tmp/work dir"
mkdir -p "$proj"
projreal=$(cd "$proj" && pwd -P)

mkdir -p "$tmp/inline"
SINLINE="$tmp/inline/transcript.jsonl"
printf '%s\n' \
  "{\"step_index\":0,\"source\":\"USER_EXPLICIT\",\"type\":\"USER_INPUT\",\"cwd\":\"$projreal\",\"created_at\":\"2026-11-24T17:09:21Z\",\"content\":\"hi\"}" > "$SINLINE"
assert_eq "$("$A" project "$SINLINE")" "$projreal" "project resolves inline cwd"

appdir="$tmp/app-data"
uuid="11111111-2222-3333-4444-555555555555"
mkdir -p "$appdir/brain/$uuid/.system_generated/logs"
SDB="$appdir/brain/$uuid/.system_generated/logs/transcript.jsonl"
printf '%s\n' \
  '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-24T17:09:21Z","content":"hello"}' > "$SDB"

proj_enc="$tmp/my space repo"
mkdir -p "$proj_enc"
proj_enc_real=$(cd "$proj_enc" && pwd -P)
proj_uri=$(python3 -I -c "import urllib.parse, sys; print('file://' + urllib.parse.quote(sys.argv[1]))" "$proj_enc_real")

python3 -I - "$appdir/conversation_summaries.db" "$uuid" "$proj_uri" <<'PY'
import json, sqlite3, sys
db_path, cid, uri = sys.argv[1], sys.argv[2], sys.argv[3]
conn = sqlite3.connect(db_path)
conn.execute(
    "CREATE TABLE conversation_summaries ("
    "conversation_id text PRIMARY KEY, "
    "workspace_uris text NOT NULL, "
    "parent_conversation_id text NOT NULL DEFAULT '', "
    "nesting_depth integer NOT NULL DEFAULT 0)"
)
conn.execute(
    "INSERT INTO conversation_summaries (conversation_id, workspace_uris, parent_conversation_id, nesting_depth) "
    "VALUES (?, ?, '', 0)",
    (cid, json.dumps([uri])),
)
conn.commit()
conn.close()
PY

assert_eq "$("$A" project "$SDB")" "$proj_enc_real" "project resolves file:// URL-encoded workspace_uris via brain parent DB"

altdir="$tmp/alt-app-data"
mkdir -p "$altdir"
uuid2="22222222-3333-4444-5555-666666666666"
mkdir -p "$tmp/detached/brain/$uuid2/.system_generated/logs"
SALT="$tmp/detached/brain/$uuid2/.system_generated/logs/transcript.jsonl"
printf '%s\n' '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-24T17:09:21Z","content":"alt"}' > "$SALT"
python3 -I - "$altdir/conversation_summaries.db" "$uuid2" "file://$projreal" "$uuid" <<'PY'
import json, sqlite3, sys
db_path, cid, uri, parent = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
conn = sqlite3.connect(db_path)
conn.execute(
    "CREATE TABLE conversation_summaries ("
    "conversation_id text PRIMARY KEY, "
    "workspace_uris text NOT NULL, "
    "parent_conversation_id text NOT NULL DEFAULT '', "
    "nesting_depth integer NOT NULL DEFAULT 0)"
)
conn.execute(
    "INSERT INTO conversation_summaries (conversation_id, workspace_uris, parent_conversation_id, nesting_depth) "
    "VALUES (?, ?, ?, 1)",
    (cid, json.dumps([uri]), parent),
)
conn.commit()
conn.close()
PY
assert_eq "$(AGY_APP_DATA_DIR="$altdir" "$A" project "$SALT")" "$projreal" "project uses AGY_APP_DATA_DIR DB"

"$A" project "$tmp/missing/transcript.jsonl" >/dev/null 2>&1
if [ "$?" -ne 0 ]; then ok "project exits nonzero on missing transcript"; else no "project exits nonzero on missing transcript"; fi

SUNRES="$tmp/unres.jsonl"
printf '%s\n' '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"no cwd"}' > "$SUNRES"
"$A" project "$SUNRES" >/dev/null 2>&1
if [ "$?" -ne 0 ]; then ok "project exits nonzero when unresolved"; else no "project exits nonzero when unresolved"; fi

echo "# stats: turns, tools, models, duration, skills read vs write, isSidechain"
SSTATS="$appdir/brain/$uuid/.system_generated/logs/rich.jsonl"
cat > "$SSTATS" <<'JSONL'
{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-24T17:00:00Z","content":"first"}
{"step_index":1,"source":"SYSTEM","type":"SYSTEM_MESSAGE","created_at":"2026-11-24T17:00:01Z","content":"sys"}
{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-24T17:01:30Z","model":"gemini-4-hydrogen-high","tool_calls":[{"name":"read_file","args":{"Path":"\"/Users/x/.gemini/skills/diagnose/SKILL.md\""}},{"name":"read_file","args":{"Path":"\"/Users/x/.gemini/skills/recall/SKILL.md\""}}]}
{"step_index":3,"source":"MODEL","type":"GENERIC","created_at":"2026-11-24T17:01:31Z","content":"tool output"}
{"step_index":4,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-24T17:02:00Z","content":"second"}
{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-24T17:03:15Z","model":"gemini-4-neon-high","tool_calls":[{"name":"read_file","arguments":{"path":"/Users/x/.gemini/skills/diagnose/SKILL.md"}},{"name":"read_file","arguments":{"path":"/Users/x/.gemini/skills/authored-skill/SKILL.md"}},{"name":"write_file","args":{"Path":"\"/Users/x/.gemini/skills/authored-skill/SKILL.md\""}},{"name":"edit_file","arguments":{"path":"/Users/x/.agents/skills/tweaked-skill/SKILL.md"}},{"name":"run_command","args":{"CommandLine":"echo hi"}}]}
JSONL

"$A" stats "$SSTATS" "$tmp/rich.stats.json" 2>/dev/null; assert_rc "$?" 0 "stats exits 0"
assert_eq "$(jq -r .user_message_count "$tmp/rich.stats.json")" "2" "user_message_count"
assert_eq "$(jq -r .turn_count "$tmp/rich.stats.json")" "4" "turn_count excludes SYSTEM and GENERIC"
assert_eq "$(jq -r .tool_call_count "$tmp/rich.stats.json")" "7" "tool_call_count"
assert_eq "$(jq -r '.tools_used | join(",")' "$tmp/rich.stats.json")" "edit_file,read_file,run_command,write_file" "tools_used unique sorted"
assert_eq "$(jq -r '.models_used | join(",")' "$tmp/rich.stats.json")" "gemini-4-hydrogen-high,gemini-4-neon-high" "models_used unique sorted"
assert_eq "$(jq -r .duration_minutes "$tmp/rich.stats.json")" "3.3" "duration_minutes rounded to 0.1"
assert_eq "$(jq -r '.skills_invoked | join(",")' "$tmp/rich.stats.json")" "diagnose,recall" "skills_invoked excludes authored skill"
assert_eq "$(jq -r .skills_invoked_count "$tmp/rich.stats.json")" "3" "skills_invoked_count counts repeated reads"
assert_eq "$(jq -r '.skills_invoked_counts | "\(.diagnose) \(.recall)"' "$tmp/rich.stats.json")" "2 1" "skills_invoked_counts"
assert_eq "$(jq -r '.skills_authored | join(",")' "$tmp/rich.stats.json")" "authored-skill,tweaked-skill" "skills_authored from write_file and edit_file"
assert_eq "$(jq -r .isSidechain "$tmp/rich.stats.json")" "false" "isSidechain false for nesting_depth 0"
assert_eq "$(jq -r '.user_turn_timestamps | length' "$tmp/rich.stats.json")" "2" "user_turn_timestamps length"
assert_eq "$(jq -r '(.user_turn_timestamps[0] < .user_turn_timestamps[1])' "$tmp/rich.stats.json")" "true" "user_turn_timestamps sorted"
jq -e '.transcript_bytes | numbers' "$tmp/rich.stats.json" >/dev/null 2>&1; assert_rc "$?" 0 "transcript_bytes numeric"
jq -e '.transcript_mtime | numbers' "$tmp/rich.stats.json" >/dev/null 2>&1; assert_rc "$?" 0 "transcript_mtime numeric"

AGY_APP_DATA_DIR="$altdir" "$A" stats "$SALT" "$tmp/side.stats.json" 2>/dev/null; assert_rc "$?" 0 "stats exits 0 for sidechain"
assert_eq "$(jq -r .isSidechain "$tmp/side.stats.json")" "true" "isSidechain true when nesting_depth > 0 or parent_conversation_id set"

echo "# normalize, slim, atomic writes, dir refusal"
"$A" normalize "$SSTATS" "$tmp/norm.jsonl" 2>/dev/null; assert_rc "$?" 0 "normalize exits 0"
cmp -s "$SSTATS" "$tmp/norm.jsonl"; assert_rc "$?" 0 "normalize copies verbatim"
"$A" slim "$SSTATS" "$tmp/slim.jsonl" 2>/dev/null; assert_rc "$?" 0 "slim exits 0"
[ -s "$tmp/slim.jsonl" ]; assert_rc "$?" 0 "slim writes output"
mkdir -p "$tmp/adir"
for subc in normalize stats slim; do
  if "$A" "$subc" "$SSTATS" "$tmp/adir" >/dev/null 2>&1; then
    no "$subc refuses directory destination"
  else
    ok "$subc refuses directory destination"
  fi
done
[ -z "$(ls -A "$tmp/adir")" ]; assert_rc "$?" 0 "no files planted inside directory destination"

echo "# is-self"
SELF1="$tmp/self1.jsonl"
printf '%s\n' '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"<USER_REQUEST>\nSession transcript to analyze (literal absolute path): /x\n</USER_REQUEST>"}' > "$SELF1"
"$A" is-self "$SELF1" >/dev/null 2>&1; assert_rc "$?" 0 "is-self detects Session transcript to analyze"

SELF2="$tmp/self2.jsonl"
printf '%s\n' '{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","content":"Findings directory to aggregate (literal absolute path): /y"}' > "$SELF2"
"$A" is-self "$SELF2" >/dev/null 2>&1; assert_rc "$?" 0 "is-self detects Findings directory to aggregate"

SELF3="$tmp/self3.jsonl"
printf '%s\n' '{"step_index":0,"type":"USER_INPUT","content":"SESSION_PATH=/tmp/x"}' > "$SELF3"
"$A" is-self "$SELF3" >/dev/null 2>&1; assert_rc "$?" 0 "is-self detects SESSION_PATH="

SELF4="$tmp/self4.jsonl"
printf '%s\n' '{"step_index":0,"source":"USER_EXPLICIT","content":"FINDINGS_DIR=/tmp/f"}' > "$SELF4"
"$A" is-self "$SELF4" >/dev/null 2>&1; assert_rc "$?" 0 "is-self detects FINDINGS_DIR="

"$A" is-self "$SSTATS" >/dev/null 2>&1; assert_rc "$?" 1 "ordinary session returns 1"
"$A" is-self "$tmp/no-such-file.jsonl" >/dev/null 2>&1; assert_rc "$?" 3 "missing session returns 3"

echo "# enumerate"
mkdir -p "$tmp/eroot/a b/.system_generated/logs" "$tmp/eroot/c/.system_generated/logs"
E1="$tmp/eroot/a b/.system_generated/logs/transcript.jsonl"
E2="$tmp/eroot/c/.system_generated/logs/other.jsonl"
printf '%s\n' '{}' > "$E1"
printf '%s\n' '{}' > "$E2"
touch -t 202611241200 "$E1" "$E2"
enum_out=$("$A" enumerate "$tmp/eroot" 2026-11-24 2026-11-25 2>/dev/null | tr '\0' '\n')
assert_eq "$enum_out" "$E1" "enumerate returns only transcript.jsonl in window with spaces preserved"

echo "# engine-bin, argv builders, l1-env, l1-writes"
assert_eq "$(AGY_BIN=/opt/custom/agy "$A" engine-bin)" "/opt/custom/agy" "engine-bin honors AGY_BIN"
fakebin="$tmp/fakebin"; mkdir -p "$fakebin"
printf '#!/bin/sh\nexit 0\n' > "$fakebin/agy"; chmod +x "$fakebin/agy"
assert_eq "$(env -u AGY_BIN PATH="$fakebin:/usr/bin:/bin" HOME="$tmp/nohome" "$A" engine-bin)" "$fakebin/agy" "engine-bin falls back to PATH"
homebin="$tmp/homebin"
mkdir -p "$homebin/.local/bin"
printf '#!/bin/sh\nexit 0\n' > "$homebin/.local/bin/agy"
chmod +x "$homebin/.local/bin/agy"
assert_eq "$(env -u AGY_BIN PATH="/usr/bin:/bin" HOME="$homebin" "$A" engine-bin)" "$homebin/.local/bin/agy" "engine-bin falls back to HOME/.local/bin/agy"
eb_fallback=$(env -u AGY_BIN PATH="/usr/bin:/bin" HOME="$tmp/nohome" "$A" engine-bin)
if [ -n "$eb_fallback" ] && { [ "$eb_fallback" = "agy" ] || [ -x "$eb_fallback" ]; }; then
  ok "engine-bin falls back to installed system path or bare agy"
else
  no "engine-bin falls back to installed system path or bare agy (got [$eb_fallback])"
fi

RP="$REPO/adapters/agy/run-print.sh"
L1=$(AGY_BIN=/opt/test/agy "$A" l1-argv gemini-helium-high | tr '\0' '\n')
assert_eq "$(printf '%s\n' "$L1" | tr '\n' ' ')" "$RP /opt/test/agy --model gemini-helium-high --dangerously-skip-permissions --disable-slash-commands --output-format text " "l1-argv exact flags"
"$A" l1-argv >/dev/null 2>&1; assert_rc "$?" 2 "l1-argv requires model"
"$A" l1-argv "" >/dev/null 2>&1; assert_rc "$?" 2 "l1-argv rejects empty model"

W1=$(AGY_BIN=/opt/test/agy "$A" warmup-argv gemini-helium-high | tr '\0' '\n')
assert_eq "$(printf '%s\n' "$W1" | tr '\n' ' ')" "$RP /opt/test/agy --model gemini-helium-high --disable-slash-commands --output-format text " "warmup-argv exact flags"
T1=$(AGY_BIN=/opt/test/agy "$A" threads-argv gemini-helium-high | tr '\0' '\n')
assert_eq "$T1" "$W1" "threads-argv matches warmup-argv"
"$A" threads-argv >/dev/null 2>&1; assert_rc "$?" 2 "threads-argv requires model"
"$A" warmup-argv >/dev/null 2>&1; assert_rc "$?" 2 "warmup-argv requires model"

L2M=$(AGY_BIN=/opt/test/agy "$A" l2-argv gemini-4-neon-high | tr '\0' '\n')
assert_eq "$(printf '%s\n' "$L2M" | tr '\n' ' ')" "$RP /opt/test/agy --model gemini-4-neon-high --dangerously-skip-permissions --disable-slash-commands --output-format text " "l2-argv with model"
L2N=$(AGY_BIN=/opt/test/agy "$A" l2-argv | tr '\0' '\n')
assert_eq "$(printf '%s\n' "$L2N" | tr '\n' ' ')" "$RP /opt/test/agy --dangerously-skip-permissions --disable-slash-commands --output-format text " "l2-argv without model"

# Verify run-print.sh bridges stdin into --print=<prompt>
echo "hello from stdin" | "$RP" /bin/echo --model m1 > "$tmp/rp.out"
assert_eq "$(cat "$tmp/rp.out")" "--model m1 --print=hello from stdin" "run-print.sh bridges stdin to --print="

"$A" l1-env >/dev/null 2>&1; assert_rc "$?" 0 "l1-env exits 0"
assert_eq "$(HOME="$tmp/h" "$A" l1-writes)" "$tmp/h/.gemini/antigravity-cli" "l1-writes default"
assert_eq "$(HOME="$tmp/h" AUTODREAM_L1_WRITES_EXTRA="/tmp/x:/tmp/y" "$A" l1-writes | tr '\n' ' ')" "$tmp/h/.gemini/antigravity-cli /tmp/x /tmp/y " "l1-writes appends extra colon-separated paths"
AUTODREAM_L1_WRITES_EXTRA="$(printf 'bad\npath')" "$A" l1-writes >/dev/null 2>&1; assert_rc "$?" 3 "l1-writes refuses newline in path"

echo "# skills-inventory"
skhome="$tmp/skhome"
mkdir -p "$skhome/.gemini/skills/alpha" "$skhome/.gemini/skills/not-a-skill" \
  "$skhome/.gemini/antigravity-cli/builtin/skills/beta" \
  "$skhome/.agents/skills/gamma" "$skhome/.agents/skills/alpha"
: > "$skhome/.gemini/skills/alpha/SKILL.md"
: > "$skhome/.gemini/antigravity-cli/builtin/skills/beta/SKILL.md"
: > "$skhome/.agents/skills/gamma/SKILL.md"
: > "$skhome/.agents/skills/alpha/SKILL.md"
assert_eq "$(HOME="$skhome" "$A" skills-inventory | tr '\n' ',')" "alpha,beta,gamma," "skills-inventory unique sorted across all three roots"

"$A" unknown-cmd >/dev/null 2>&1; assert_rc "$?" 2 "unknown subcommand exits 2"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
