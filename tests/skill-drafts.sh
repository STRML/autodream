#!/bin/bash
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
. "$HERE/lib-tmp.sh"
suite_tmp drafts || exit 1
. "$HERE/lib-assert.sh"
pass=0; fail=0
day=2026-11-30
past=2026-11-29
bin="$REPO/bin/skill-drafts.sh"

setup() {
  export HOME="$SUITE_TMP/$1/home" AUTODREAM_DIR="$SUITE_TMP/$1/state"
  export DREAMS_DIR="$SUITE_TMP/$1/dreams" MOCK_DRAFT_LOG="$SUITE_TMP/$1/calls"
  export AGENTS_SKILLS_DIR="$HOME/.agents/skills" CLAUDE_SKILLS_DIR="$HOME/.claude/skills"
  export L1_CONFINE_TOOL=sandbox-exec AUTODREAM_SKILL_DRAFTS=1 AUTODREAM_SKILL_DRAFT_TIMEOUT=2
  unset MOCK_DRAFT_ANSWER MOCK_DRAFT_MODE MOCK_DRAFT_EVIDENCE MOCK_DRAFT_GATE AUTODREAM_SKILL_DRAFTS_MAX
  unset AUTODREAM_WINDOW AUTODREAM_NOTES_FILE AUTODREAM_VAULT_DIR AUTODREAM_CONFIG
  fd="$AUTODREAM_DIR/findings/$day"
  rows="$fd/skill-candidates.jsonl"
  drafts="$AUTODREAM_DIR/skill-drafts"
  out="$SUITE_TMP/$1/out"
  transcript="$SUITE_TMP/$1/real session.jsonl"
  mkdir -p "$fd" "$AUTODREAM_DIR/findings/$past" "$HOME" "$DREAMS_DIR"
  printf 'AUTODREAM_QUESTIONS_BEGIN\n## Open questions\nNone.\nAUTODREAM_QUESTIONS_END\n<!-- autodream:open-questions=0 -->\n' > "$DREAMS_DIR/$day.md"
  printf 'procedures_rows: 1\n' > "$fd/run-stats.txt"
  printf '# skills-inventory.txt — authoritative active on-disk skill list\n' > "$fd/skills-inventory.txt"
  printf '# Operator notes\n\nNo active operator notes.\n' > "$fd/operator-notes.md"
  printf '{"type":"user","message":{"content":"sync only the output files"}}\n' > "$transcript"
  use_transcript
}

candidate() {
  jq -cn --arg name "$1" --arg hash "$2" --arg date "$past" \
    '{name:$name,trigger:"When syncing output files",scope:"global",evidence:[{date:$date,hash:$hash}],steps:["List output files","Sync output files"],script:null}'
}

use_transcript() {
  hash=$(printf '%s' "$transcript" | shasum -a 1 | cut -c1-12)
  printf '%s\n' "$transcript" > "$AUTODREAM_DIR/findings/$past/sessions.txt"
  printf '%s\tclaude\n' "$hash" > "$AUTODREAM_DIR/findings/$past/sessions-source.txt"
  candidate sync-output "$hash" > "$rows"
}

edit_candidate() { jq -c "$1" "$rows" > "$rows.new" && mv "$rows.new" "$rows"; }

start_gated_run() {
  export MOCK_DRAFT_GATE="$out.release" AUTODREAM_SKILL_DRAFT_TIMEOUT=10
  /bin/bash "$bin" "$day" > "$out" 2> "$out.err" &
  gated_pid=$!
  local n=0
  while [ ! -f "$MOCK_DRAFT_GATE.ready" ] && kill -0 "$gated_pid" 2>/dev/null && [ "$n" -lt 500 ]; do
    sleep 0.02; n=$((n + 1))
  done
  [ -f "$MOCK_DRAFT_GATE.ready" ]
}

finish_gated_run() {
  touch "$MOCK_DRAFT_GATE"
  wait "$gated_pid"
}

run() { /bin/bash "$bin" "$day" > "$out" 2> "$out.err"; }
stats() { grep -Fxq "skill_drafts: written=$1 skipped=$2 failed=$3 candidates=$4" "$out"; }
reason() { grep -Fxq "skill_drafts_$1: $2" "$out"; }
no_draft() { [ ! -e "$drafts/sync-output" ]; }
no_worker() { [ ! -e "$MOCK_DRAFT_LOG" ]; }
run_case() {
  if ( "$@" && exit 0; [ -z "${out:-}" ] || cat "$out" "$out.err" >&2; exit 1 ); then
    ok "$1"
  else
    no "$1"
  fi
}
answer() { export MOCK_DRAFT_ANSWER="$SUITE_TMP/answer.json"; printf '%s' "$1" > "$MOCK_DRAFT_ANSWER"; }
rejects_answer() { run && stats 0 0 1 1 && [ -s "$MOCK_DRAFT_LOG" ] && no_draft; }
manifest_hash() { jq -r '.evidence[0].hash' "$drafts/sync-output/MANIFEST.json"; }

mkdir -p "$SUITE_TMP/shim"
export PATH="$SUITE_TMP/shim:$PATH" CLAUDE_BIN=claude
ln -s "$HERE/mock-claude.sh" "$SUITE_TMP/shim/claude"
cat > "$SUITE_TMP/shim/sandbox-exec" <<'EOF'
#!/bin/bash
shift 2
[ "${MOCK_DRAFT_REFUSE:-0}" != 1 ] || exit 1
if [ "$1" = /bin/sh ] && [ "$#" -eq 6 ]; then printf ok > "$5/in"; exit; fi
[ "${MOCK_DRAFT_REFUSE_ENGINE:-0}" != 1 ] || exit 1
if [ "${MOCK_DRAFT_REFUSE_AFTER_WRITE:-0}" = 1 ] && [ -s "$MOCK_DRAFT_LOG" ]; then exit 1; fi
export MOCK_DRAFT_CONFINED=1
exec "$@"
EOF
chmod +x "$SUITE_TMP/shim/sandbox-exec"

test_malformed_line() {
  setup malformed
  { printf 'bad JSON\n'; candidate sync-output "$hash"; } > "$rows"
  run && stats 1 1 0 2 && reason malformed 1 && [ "$(manifest_hash)" = "$hash" ]
}

test_unconfined() {
  setup unconfined
  for tool in missing sandbox-exec; do
    L1_CONFINE_TOOL="$tool" MOCK_DRAFT_REFUSE=1 run || return 1
    grep -Fxq 'skill_drafts: unconfined' "$out" && no_worker && no_draft || return 1
  done
  MOCK_DRAFT_REFUSE_ENGINE=1 run && grep -Fxq 'skill_drafts: unconfined' "$out" && no_worker && no_draft
}

test_partial_confinement_counts() {
  setup partial-confine
  candidate another-skill "$hash" >> "$rows"
  MOCK_DRAFT_REFUSE_AFTER_WRITE=1 run && stats 1 0 1 2 &&
    grep -Fxq 'skill_drafts: unconfined' "$out" &&
    [ -f "$drafts/sync-output/SKILL.md" ] && [ ! -e "$drafts/another-skill" ]
}

test_retains_command_after_long_metadata() {
  setup long-metadata
  jq -cn '{type:"assistant",metadata:("m"*3000),message:{role:"assistant",
    content:[{type:"tool_use",name:"Bash",input:{command:((" "*2000)+"rsync LATE-COMMAND")}}]}}' > "$transcript"
  AUTODREAM_SLIM_HEAD=1 AUTODREAM_SLIM_TAIL=1 AUTODREAM_SLIM_FULL=1 AUTODREAM_SLIM_CAP=1 \
    AUTODREAM_SLIM_MAXLINE=1 AUTODREAM_SLIM_RESHAPE=0 AUTODREAM_SLIM_TOOLRESULT=1 AUTODREAM_SLIM_THINKING=1 \
    MOCK_DRAFT_EVIDENCE="$out.evidence" run &&
    stats 1 0 0 1 && grep -Fq 'rsync LATE-COMMAND' "$out.evidence" &&
    ! grep -Fq '"metadata"' "$out.evidence"
}

test_dense_transcript_keeps_both_ends() {
  setup dense
  jq -cn 'range(440) as $i | {type:"assistant",message:{role:"assistant",content:[
    {type:"tool_use",name:"Bash",input:{command:("command-\($i)-" + ("x" * (1000 - ("command-\($i)-" | length))))}}]}}' > "$transcript"
  MOCK_DRAFT_EVIDENCE="$out.evidence" run && stats 1 0 0 1 &&
    grep -Fq 'command-0-' "$out.evidence" && grep -Fq 'command-439-' "$out.evidence" &&
    grep -Fq 'lines elided by autodream for size' "$out.evidence" &&
    [ "$(wc -c < "$out.evidence")" -lt 262144 ]
}

test_normalizes_and_windows_evidence() {
  setup evidence-window
  printf '%s\tomp\n' "$hash" > "$AUTODREAM_DIR/findings/$past/sessions-source.txt"
  printf '%s\n' \
    '{"type":"session","id":"session","cwd":"/tmp/project"}' \
    '{"type":"message","id":"before","timestamp":"2026-11-28T23:59:59Z","message":{"role":"user","content":"OUTSIDE-DAY"}}' \
    '{"type":"message","id":"branch","parentId":"before","timestamp":"2026-11-29T12:00:00Z","message":{"role":"user","content":"OFF-BRANCH"}}' \
    '{"type":"message","id":"kept","parentId":"before","timestamp":"2026-11-29T12:00:01Z","message":{"role":"user","content":"KEPT-TURN"}}' \
    '{"type":"message","id":"after","parentId":"kept","timestamp":"2026-11-30T00:00:00Z","message":{"role":"user","content":"OUTSIDE-DAY"}}' > "$transcript"
  TZ=UTC MOCK_DRAFT_EVIDENCE="$out.evidence" run &&
    stats 1 0 0 1 && grep -Fq 'KEPT-TURN' "$out.evidence" &&
    grep -Fq '"source":"omp"' "$out.evidence" && ! grep -Eq 'OUTSIDE-DAY|OFF-BRANCH' "$out.evidence"
}

test_bad_source_or_preprocessing_fails_closed() {
  setup bad-source
  local map="$AUTODREAM_DIR/findings/$past/sessions-source.txt" source
  for source in '' unknown omp; do
    printf '%s\t%s\n' "$hash" "$source" > "$map"
    run && stats 0 0 1 1 && no_worker || return 1
  done
  printf '%s\tclaude\n' "$hash" > "$map"
  printf '{"type":"user","timestamp":"2026-11-30T12:00:00Z","message":{"content":"other day"}}\n' > "$transcript"
  TZ=UTC run && stats 0 0 1 1 && no_worker
}

test_unknown_evidence() {
  setup unknown
  candidate sync-output aaaaaaaaaaaa > "$rows"
  printf '{"session_path":"%s"}\n' "$transcript" > "$AUTODREAM_DIR/findings/$past/aaaaaaaaaaaa.json"
  run && stats 0 1 0 1 && reason unresolved 1 && no_worker
}

test_unreadable_worklist() {
  setup unreadable
  local worklist="$AUTODREAM_DIR/findings/$past/sessions.txt"
  rm "$worklist" && mkdir "$worklist" || return 1
  run && stats 0 0 1 1 && no_worker
}

test_bad_items_leave_three_usable_transcripts() {
  setup mixed-evidence
  local map="$AUTODREAM_DIR/findings/$past/sessions-source.txt" entries n p h
  entries=$(jq -c --arg h "$hash" --arg d "$past" '.evidence + [{date:$d,hash:$h}] | .[0].date = "2026-11-28"' "$rows")
  printf '%s\tunknown\n' "$hash" > "$map"
  for n in 1 2 3; do
    p="$transcript.$n"
    printf '{"type":"user","message":{"content":"GOOD-EVIDENCE-%s"}}\n' "$n" > "$p"
    h=$(printf '%s' "$p" | shasum -a 1 | cut -c1-12)
    printf '%s\n' "$p" >> "$AUTODREAM_DIR/findings/$past/sessions.txt"
    printf '%s\tclaude\n' "$h" >> "$map"
    entries=$(jq -c --arg h "$h" --arg d "$past" '. + [{date:$d,hash:$h}]' <<< "$entries")
  done
  jq -c --argjson evidence "$entries" '.evidence = $evidence' "$rows" > "$rows.new" && mv "$rows.new" "$rows"
  MOCK_DRAFT_EVIDENCE="$out.evidence" run && stats 1 0 0 1 && reason unreadable 2 &&
    grep -Fxq 'sync-output 3 claude-sonnet-5-5' "$MOCK_DRAFT_LOG" &&
    [ "$(grep -o 'GOOD-EVIDENCE-[123]' "$out.evidence")" = "$(printf 'GOOD-EVIDENCE-1\nGOOD-EVIDENCE-2\nGOOD-EVIDENCE-3')" ]
}

test_changed_snapshot_refuses_otherwise_usable_evidence() {
  setup changed-snapshot
  local ledgers="$AUTODREAM_DIR/findings" file day_work day_sources past_work past_sources
  for file in sessions.txt sessions-source.txt; do cp "$ledgers/$past/$file" "$ledgers/$day/$file"; done
  day_work=$(shasum -a 256 < "$ledgers/$day/sessions.txt" | cut -d ' ' -f1)
  day_sources=$(shasum -a 256 < "$ledgers/$day/sessions-source.txt" | cut -d ' ' -f1)
  past_work=$(shasum -a 256 < "$ledgers/$past/sessions.txt" | cut -d ' ' -f1)
  past_sources=$(shasum -a 256 < "$ledgers/$past/sessions-source.txt" | cut -d ' ' -f1)
  printf '\n' >> "$ledgers/$day/sessions-source.txt"
  jq -c --arg d "$day" '.evidence += [(.evidence[0] | .date = $d)]' "$rows" > "$rows.new" && mv "$rows.new" "$rows"
  AUTODREAM_SKILL_SESSION_LEDGERS=$(printf '%s\t%s\t%s\n' "$day" "$day_work" "$day_sources" "$past" "$past_work" "$past_sources") \
    run && stats 0 0 1 1 && no_worker && grep -Fq 'sessions-source.txt differs from the runner snapshot' "$out.err"
}

test_missing_or_linked_transcript() {
  setup transcript
  mv "$transcript" "$transcript.target" || return 1
  run && stats 0 1 0 1 && reason unresolved 1 && no_worker || return 1
  ln -s "$transcript.target" "$transcript" || return 1
  run && stats 0 1 0 1 && reason unresolved 1 && no_worker
}

test_slim_failure() {
  setup slim
  local support="$AUTODREAM_DIR/slim-transcript.sh"
  printf '#!/bin/bash\nprintf attempted > "$MOCK_DRAFT_LOG.slim"\nexit 1\n' > "$support"
  chmod +x "$support"
  run && stats 0 0 1 1 && [ -s "$MOCK_DRAFT_LOG.slim" ] && no_worker
}

test_transcript_that_cannot_fit_reports_the_cap() {
  setup over-cap
  local support="$AUTODREAM_DIR/slim-transcript.sh"
  printf '#!/bin/bash\nhead -c 262144 /dev/zero > "$2"\n' > "$support"
  chmod +x "$support"
  run && stats 0 0 1 1 && reason unreadable 1 && no_worker &&
    grep -Fq 'cannot fit an evidence transcript under 256 KiB' "$out.err"
}

test_worker_failure() {
  setup worker
  run && stats 1 0 0 1 || return 1
  local old="$hash" mode
  mv "$transcript" "$transcript.new"
  transcript="$transcript.new"
  use_transcript
  answer '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\nname: sync-output\n---\nLinked answer\n"}]}'
  for mode in timeout failure empty linked; do
    MOCK_DRAFT_MODE="$mode" run && stats 0 0 1 1 && [ "$(manifest_hash)" = "$old" ] || return 1
  done
  [ "$(wc -l < "$MOCK_DRAFT_LOG" | tr -d ' ')" = 5 ]
}

test_worker_warning_keeps_only_stderr_tail() {
  setup worker-stderr
  MOCK_DRAFT_MODE=diagnostic run && stats 0 0 1 1 && no_draft &&
    python3 -c '
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
assert len(lines) == 1, lines
assert lines[0] == "WARNING: skill-drafts: sync-output: worker exited with status 7: " + "é" * 1987 + " line1 line2", lines
' "$out.err"
}

test_answer_shape_or_name() {
  setup shape
  local wrong='{"name":"other-skill","files":[{"path":"SKILL.md","content":"---\nname: other-skill\n---\n# Skill\n"}]}'
  answer "[$wrong]"; rejects_answer || return 1
  answer "$wrong"; rejects_answer || return 1
  answer "$wrong $wrong"; rejects_answer
}

test_answer_paths() {
  setup paths
  local path
  for path in "$SUITE_TMP/escape" scripts/../escape scripts/nested/linked.sh notes.md SKILL.md; do
    answer "$(jq -cn --arg p "$path" '{name:"sync-output",files:[{path:"SKILL.md",content:"---\nname: sync-output\n---\n# Skill\n"},{path:$p,content:"a"}]}')"
    rejects_answer || return 1
  done
  [ ! -e "$SUITE_TMP/escape" ]
}

test_answer_limits_and_encoding() {
  setup limits
  export MOCK_DRAFT_ANSWER="$SUITE_TMP/answer.json"
  local extra
  for extra in '[range(8)|{path:"scripts/file\(.)",content:"ok"}]' \
    '[{path:"references/big.md",content:("é"*32769)}]' \
    '[range(4)|{path:"references/big\(.).md",content:("x"*65536)}]' \
    '[{path:"references/nul.md",content:"a\u0000b"}]'; do
    jq -cn '{name:"sync-output",files:([{path:"SKILL.md",content:"---\nname: sync-output\n---\n# Skill\n"}] + ('"$extra"'))}' > "$MOCK_DRAFT_ANSWER"
    rejects_answer || return 1
  done
  printf '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\\nname: sync-output\\n---\\n\377"}]}' > "$MOCK_DRAFT_ANSWER"
  rejects_answer
}

test_inventory_line_with_description() {
  setup inventory
  printf 'other-skill\tA thing\nplug:sync-output\tSync the output files\n' > "$fd/skills-inventory.txt"
  run && stats 0 1 0 1 && reason installed 1 && no_worker
}

test_credential_text() {
  setup credential
  local secret
  for secret in "ghp_$(printf 'a%.0s' $(seq 1 30))" "AKIA$(printf 'A%.0s' $(seq 1 16))"; do
    answer "$(jq -cn --arg s "$secret" '{name:"sync-output",files:[{path:"SKILL.md",content:("---\nname: sync-output\n---\n" + $s)}]}')"
    rejects_answer || return 1
  done
}

test_bypass_text() {
  setup bypass
  local forbidden
  for forbidden in dangerouslyDisableSandbox --dangerously-skip-permissions bypassPermissions; do
    answer "$(jq -cn --arg text "$forbidden" '{name:"sync-output",files:[{path:"SKILL.md",content:"---\nname: sync-output\n---\n# Skill\n"},{path:"references/unsafe.md",content:$text}]}')"
    rejects_answer || return 1
  done
}

test_script_syntax() {
  setup syntax
  local path code
  for path in scripts/broken.sh scripts/broken.py; do
    case "$path" in *.sh) code='if true; then' ;; *.py) code='def broken(' ;; esac
    answer "$(jq -cn --arg path "$path" --arg code "$code" '{name:"sync-output",files:[{path:"SKILL.md",content:"---\nname: sync-output\n---\n# Skill\n"},{path:$path,content:$code}]}')"
    rejects_answer || return 1
  done
}

test_script_warning_omits_answer_source() {
  setup syntax-warning
  answer '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\nname: sync-output\n---\n# Skill\n"},{"path":"scripts/broken.py","content":"def PRIVATE_ANSWER_SOURCE(\n"}]}'
  rejects_answer && grep -Eq '^WARNING:.*syntax check failed.*broken\.py' "$out.err" &&
    ! grep -Fq 'PRIVATE_ANSWER_SOURCE' "$out.err"
}

test_publish_failure() {
  setup publish
  printf keep > "$drafts"
  run && stats 0 0 1 1 && [ "$(cat "$drafts")" = keep ] || return 1
  rm "$drafts" && mkdir "$drafts" && ln -s "$HOME" "$drafts/sync-output" || return 1
  run && stats 0 0 1 1 && [ -L "$drafts/sync-output" ] && [ -z "$(find "$drafts" -name '.stage-*')" ]
}

test_same_evidence() {
  setup same
  run && stats 1 0 0 1 || return 1
  run && stats 0 1 0 1 && reason unchanged 1 && [ "$(manifest_hash)" = "$hash" ] &&
    [ "$(wc -l < "$MOCK_DRAFT_LOG" | tr -d ' ')" = 1 ]
}

test_replace_evidence() {
  setup replace
  run && stats 1 0 0 1 || return 1
  local before="$hash"
  cp "$transcript" "$transcript.new"
  hash=$(printf '%s' "$transcript.new" | shasum -a 1 | cut -c1-12)
  printf '%s\n' "$transcript.new" >> "$AUTODREAM_DIR/findings/$past/sessions.txt"
  printf '%s\tclaude\n' "$hash" >> "$AUTODREAM_DIR/findings/$past/sessions-source.txt"
  candidate sync-output "$hash" > "$rows"
  answer '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\nname: sync-output\n---\nReplacement\n"}]}'
  MOCK_DRAFT_MODE=failure run && stats 0 0 1 1 && [ "$(manifest_hash)" = "$before" ] || return 1
  if [ "$(id -u)" -ne 0 ]; then
    MOCK_DRAFT_MODE=block-publish run || return 1
    chmod 700 "$drafts" || return 1
    stats 0 0 1 1 && [ "$(manifest_hash)" = "$before" ] || return 1
  fi
  run && stats 1 0 0 1 && [ "$(manifest_hash)" = "$hash" ] && grep -Fxq Replacement "$drafts/sync-output/SKILL.md" &&
    [ -z "$(find "$drafts" -name '.stage-*')" ]
}

test_unconfined_reports_once() {
  setup unconfined-once
  MOCK_DRAFT_REFUSE_ENGINE=1 run && [ "$(grep '^skill_drafts: ' "$out" | tail -n 1)" = 'skill_drafts: unconfined' ]
}

test_reworded_candidate_keeps_its_draft() {
  setup reworded-candidate
  run && stats 1 0 0 1 || return 1
  edit_candidate '.trigger = "When output files need a sync" | .steps = ["Find outputs","Copy them","Check them"] | .script = "A sync helper"' || return 1
  run && stats 0 1 0 1 && reason unchanged 1 && [ "$(wc -l < "$MOCK_DRAFT_LOG" | tr -d ' ')" = 1 ] &&
    [ "$(jq -r .trigger "$drafts/sync-output/MANIFEST.json")" = 'When syncing output files' ]
}

test_longest_valid_candidate_keeps_a_readable_manifest() {
  setup longest-candidate
  python3 -c '
import json, pathlib, sys
rows = pathlib.Path(sys.argv[1])
row = json.loads(rows.read_text())
row.update(trigger="\U0001f41d" * 300, script="\U0001f41d" * 300, scope="\U0001f41d" * 255, steps=["\U0001f41d" * 2000] * 8)
rows.write_text(json.dumps(row) + "\n")
' "$rows"
  run && stats 1 0 0 1 && [ "$(/bin/bash "$bin" --list | wc -l | tr -d ' ')" = 1 ] || return 1
  run && stats 0 1 0 1 && reason unchanged 1 || return 1
  edit_candidate '.steps[0] += "x"' && run && stats 0 1 0 1 && reason malformed 1
}

test_frontmatter_names_the_skill() {
  setup frontmatter-name
  local front
  for front in 'name: other-skill' 'description: Sync.' 'name: sync-output\nname: other-skill' \
    'name: sync-output\n"name": other-skill' 'name: sync-output\n  extra' '  name: sync-output' 'name: sync-output-2'; do
    answer '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\n'"$(printf '%s' "$front" | sed 's/"/\\"/g')"'\n---\nname: sync-output\n"}]}'
    rejects_answer || return 1
  done
  for front in '"na\\u006de": other-skill' '? name\n: other-skill' '!!str name: other-skill' '&key name: other-skill' '{name: other-skill}' '--- \nname: other-skill' \
    'description: x\0342\0200\0250name: other-skill' '# x\rname: other-skill'; do
    answer "$(jq -cn --arg front "name: sync-output
$(printf '%b' "$front")" '{name:"sync-output",files:[{path:"SKILL.md",content:("---\n" + $front + "\n---\nBody\n")}]}')"
    rejects_answer || return 1
  done
  for front in 'description: "x\nname: sync-output\n"' 'metadata:\n  a: "x\nname: sync-output\n"' 'tools: [Read,\nname: sync-output\n]'; do
    answer "$(jq -cn --arg front "$(printf '%b' "$front")" '{name:"sync-output",files:[{path:"SKILL.md",content:("---\n" + $front + "\n---\nBody\n")}]}')"
    rejects_answer || return 1
  done
  for front in 'description: >-\n  Sync.\nname: sync-output\nallowed-tools:\n- Read\nmetadata:\n  name: other-skill' \
    'description: Sync.\nname: sync-output' "name: 'sync-output'" 'name: \"sync-output\" # skill' 'name: sync-output\r\ndescription: |\r\n  name: other-skill'; do
    answer '{"name":"sync-output","files":[{"path":"SKILL.md","content":"---\n'"$front"'\n---\nBody\n"}]}'
    run && stats 1 0 0 1 && /bin/bash "$bin" --drop sync-output || return 1
  done
}

test_repository_skill_counts_as_installed() {
  local root skills
  for root in checkout worktree; do
    for skills in .agents/skills .claude/skills; do
      setup "repository-${root}-${skills%%/*}"
      local repo="$SUITE_TMP/repository-${root}-${skills%%/*}/my-repo" cwd
      git init -q "$repo" &&
        git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init || return 1
      cwd="$repo"
      if [ "$root" = worktree ]; then
        cwd="$repo-tree"
        git -C "$repo" worktree add -q "$cwd" || return 1
      fi
      mkdir -p "$cwd/src"
      jq -cn --arg cwd "$cwd/src" '{type:"user",cwd:$cwd,message:{content:"sync only the output files"}}' > "$transcript"
      edit_candidate '.scope = "my-repo"' || return 1
      mkdir -p "$repo/$skills/sync-output"
      run && stats 0 1 0 1 && reason installed 1 && no_worker || return 1
      rmdir "$repo/$skills/sync-output"
      run && stats 1 0 0 1 && [ -f "$drafts/sync-output--my-repo/SKILL.md" ] || return 1
    done
  done
}

test_repository_skill_installed_while_a_draft_is_building() {
  local skills cwd
  for skills in .agents/skills .claude/skills; do
    setup "late-install-${skills%%/*}"
    cwd="$SUITE_TMP/late-install-${skills%%/*}/my-repo"
    mkdir -p "$cwd"
    jq -cn --arg cwd "$cwd" '{type:"user",cwd:$cwd,message:{content:"sync only the output files"}}' > "$transcript"
    edit_candidate '.scope = "my-repo"' || return 1
    start_gated_run || { finish_gated_run; return 1; }
    mkdir -p "$cwd/$skills/sync-output"
    finish_gated_run && stats 0 1 0 1 && reason installed 1 && [ ! -e "$drafts/sync-output--my-repo" ] || return 1
  done
}

test_scope_with_a_line_separator_is_malformed() {
  setup scope-separator
  local separator
  for separator in '\u2028' '\u2029' '\u0085'; do
    edit_candidate ".scope = \"my${separator}project\"" && run && stats 0 1 0 1 && reason malformed 1 && no_worker || return 1
  done
}

test_worklist_hash_matches_session_hash() {
  setup worklist-hash
  python3 - "$REPO/bin/skill-drafts.py" "$REPO/bin/lib-project.sh" "$AUTODREAM_DIR/findings/$past" <<'PY'
import importlib.util, os, pathlib, subprocess, sys
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("sd", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(mod)
folder = pathlib.Path(sys.argv[3])
paths = [b"/plain.jsonl", b"/a b/'q\"$x`.jsonl", b"/back\\slash\\n", "/\u00e9\U0001f41d.jsonl".encode(), b"/latin-\xe9", b"/ends in space "]
expected = {
    subprocess.check_output(["/bin/bash", "-c", '. "$1"; session_hash "$2"', "t", sys.argv[2], path]).decode(): pathlib.Path(os.fsdecode(path))
    for path in paths
}
(folder / "sessions.txt").write_bytes(b"\n".join([paths[0], b"", *paths]))
with patch.object(subprocess, "Popen", side_effect=AssertionError("worklist spawned a process")):
    actual, _ = mod.worklist(folder.name, None)
assert actual == expected, (actual, expected)
PY
}

test_window_off_keeps_the_whole_transcript() {
  setup window-off
  printf '{"type":"user","timestamp":"2026-11-30T12:00:00Z","message":{"content":"OTHER-DAY"}}\n' > "$transcript"
  TZ=UTC run && stats 0 0 1 1 && no_worker || return 1
  TZ=UTC AUTODREAM_WINDOW=0 MOCK_DRAFT_EVIDENCE="$out.evidence" run && stats 1 0 0 1 &&
    grep -Fq OTHER-DAY "$out.evidence" && /bin/bash "$bin" --drop sync-output || return 1
  printf 'session_window: off\n' >> "$fd/run-stats.txt"
  TZ=UTC run && stats 1 0 0 1
}

test_decline_or_drop_while_a_draft_is_building() {
  local mode expected
  for mode in decline drop both; do
    setup "withdrawn-$mode"
    start_gated_run || { finish_gated_run; return 1; }
    expected=declined
    if [ "$mode" = drop ]; then expected=dropped
    else /bin/bash "$REPO/bin/autodream-note.sh" --expires 2027-02-27 "skill candidate sync-output declined" > /dev/null; fi
    [ "$mode" = decline ] || /bin/bash "$bin" --drop sync-output || { finish_gated_run; return 1; }
    finish_gated_run && stats 0 1 0 1 && reason "$expected" 1 && no_draft || return 1
    unset MOCK_DRAFT_GATE
  done
  setup dropped-before
  run && stats 1 0 0 1 && /bin/bash "$bin" --drop sync-output && run && stats 1 0 0 1
}

test_expired_decline_does_not_block() {
  setup expired-decline
  printf -- '- [2026-08-01] (expires 2026-11-01) skill candidate sync-output declined\n' > "$AUTODREAM_DIR/notes.md"
  run && stats 1 0 0 1
}

test_decline_is_scoped() {
  setup declined-scope
  printf '# Operator notes\n- [2026-11-29] (expires 2027-02-27) skill candidate sync-output--repo-a declined\n' > "$fd/operator-notes.md"
  candidate sync-output "$hash" | jq -c '.scope = "repo-a"' > "$rows"
  candidate sync-output "$hash" | jq -c '.scope = "repo-b"' >> "$rows"
  run && stats 1 1 0 2 && reason declined 1 || return 1
  [ -d "$drafts/sync-output--repo-b" ] && [ ! -e "$drafts/sync-output--repo-a" ] || return 1
  setup declined-literal-scope
  printf '# Operator notes\n- [2026-11-29] (expires 2027-02-27) skill candidate sync-output--My Repo.v2 declined\n' > "$fd/operator-notes.md"
  candidate sync-output "$hash" | jq -c '.scope = "My Repo.v2"' > "$rows"
  run && stats 0 1 0 1 && reason declined 1 && no_worker
}

test_transcript_that_fits_is_whole() {
  setup whole
  python3 -c 'import json
for i in range(1200): print(json.dumps({"type":"assistant","timestamp":"2026-11-29T18:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"L%04d"%i}]}}))' > "$transcript"
  AUTODREAM_DIR="$AUTODREAM_DIR" python3 - "$REPO/bin/skill-drafts.py" "$transcript" "$SUITE_TMP/whole.jsonl" <<'PY'
import importlib.util, pathlib, re, sys
spec = importlib.util.spec_from_file_location("sd", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
out = pathlib.Path(sys.argv[3])
mod.fit_transcript(pathlib.Path(sys.argv[2]), out)
sys.exit(0 if len(set(re.findall(r"L(\d{4})", out.read_text()))) == 1200 else 1)
PY
}

test_declined_or_installed() {
  setup excluded
  printf '# Operator notes\n- [2026-11-29] (expires 2027-02-27) skill candidate sync-output declined\n' > "$fd/operator-notes.md"
  printf 'from-inventory\n' > "$fd/skills-inventory.txt"
  mkdir -p "$AGENTS_SKILLS_DIR/from-agents" "$CLAUDE_SKILLS_DIR/from-claude"
  local name
  for name in from-inventory from-agents from-claude; do candidate "$name" "$hash" >> "$rows"; done
  run && stats 0 4 0 4 && reason declined 1 && reason installed 3 && no_worker
}

test_unknown_exclusions_suppress_drafts() {
  setup unknown-exclusions
  rm "$fd/operator-notes.md" || return 1
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker || return 1
  printf '# Operator notes\n' > "$fd/operator-notes.md"
  printf '# skills-inventory.txt unavailable from: omp\nother-skill\n' >> "$fd/skills-inventory.txt"
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker || return 1
  rm "$fd/skills-inventory.txt" || return 1
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker || return 1
  printf '# skills-inventory.txt unavailable\n' > "$fd/skills-inventory.txt"
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker || return 1
  printf '# skills-inventory.txt — authoritative active on-disk skill list\n' > "$fd/skills-inventory.txt"
  printf '# Operator notes\n\n## note: notes.md — UNREADABLE\n' > "$fd/operator-notes.md"
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker || return 1
  rm "$fd/operator-notes.md" && mkdir "$fd/operator-notes.md" || return 1
  run && grep -Fxq 'skill_drafts: unmeasured' "$out" && no_worker && no_draft
}

test_cleanup_spares_only_locked_stages() {
  setup stage-owner
  mkdir -p "$drafts/.stage-stale" "$drafts/.stage-live" && touch "$drafts/.published-abandoned" "$drafts/.dropped-abandoned" || return 1
  python3 -c '
import fcntl, os, subprocess, sys
owner = os.open(sys.argv[1], os.O_RDONLY)
fcntl.flock(owner, fcntl.LOCK_EX)
subprocess.run(["/bin/bash", *sys.argv[2:]], check=True, stdout=subprocess.DEVNULL)
' "$drafts/.stage-live" "$bin" "$day" &&
    [ ! -e "$drafts/.stage-stale" ] && [ -d "$drafts/.stage-live" ] &&
    [ -z "$(find "$drafts" -name '.published-*' -o -name '.dropped-*')" ] || return 1
  run && [ ! -e "$drafts/.stage-live" ]
}

test_stage_cleanup_continues_after_delete_failure() {
  setup cleanup-failure
  mkdir -p "$drafts" || return 1
  python3 -B -c '
import pathlib, runpy, sys
from unittest.mock import patch

clean_leftovers = runpy.run_path(sys.argv[1])["clean_leftovers"]
root = pathlib.Path(sys.argv[2])
for name in ("first", "next"):
    (root / f".stage-{name}").mkdir()
with patch("shutil.rmtree", side_effect=[PermissionError("fixture denied"), None]) as remove:
    clean_leftovers(root)
assert {call.args[0].name for call in remove.call_args_list} == {".stage-first", ".stage-next"}
' "$REPO/bin/skill-drafts.py" "$drafts" 2> "$out.err" &&
    grep -Eq '^WARNING:.*could not remove stage:.*fixture denied' "$out.err"
}

test_interrupted_stage() {
  setup interrupted
  export MOCK_DRAFT_MODE=timeout
  /bin/bash "$bin" "$day" > "$out" 2> "$out.err" &
  local pid=$! n=0
  while [ ! -s "$MOCK_DRAFT_LOG" ] && kill -0 "$pid" 2>/dev/null && [ "$n" -lt 100 ]; do
    sleep 0.02; n=$((n + 1))
  done
  [ -s "$MOCK_DRAFT_LOG" ] || { wait "$pid" 2>/dev/null; return 1; }
  kill -KILL "$pid" && { wait "$pid" 2>/dev/null || true; }
  [ -z "$(/bin/bash "$bin" --list)" ] || return 1
  unset MOCK_DRAFT_MODE
  run && stats 1 0 0 1 && [ "$(/bin/bash "$bin" --list | cut -f1)" = sync-output ] &&
    [ -z "$(find "$drafts" -name '.stage-*')" ]
}

test_drop_refusals() {
  setup drop
  mkdir -p "$drafts" && ln -s "$HOME" "$drafts/link" || return 1
  local name rc
  for name in link ../home foo/bar dot.name; do
    /bin/bash "$bin" --drop "$name" > "$out" 2> "$out.err"; rc=$?
    [ "$rc" = 2 ] && [ -L "$drafts/link" ] && [ -d "$HOME" ] || return 1
  done
  run && stats 1 0 0 1 && /bin/bash "$bin" --drop sync-output && no_draft
}

test_drop_while_building_and_publishing() {
  setup live-stage
  run && stats 1 0 0 1 || return 1
  candidate another-skill "$hash" > "$rows"
  export MOCK_DRAFT_GATE="$out.release" AUTODREAM_SKILL_DRAFT_TIMEOUT=10
  /bin/bash "$bin" "$day" > "$out" 2> "$out.err" &
  local pid=$! rc=0 n=0 bounded
  bounded=$(command -v timeout || command -v gtimeout) || return 1
  while [ ! -f "$MOCK_DRAFT_GATE.ready" ] && kill -0 "$pid" 2>/dev/null && [ "$n" -lt 150 ]; do
    sleep 0.02; n=$((n + 1))
  done
  if [ ! -f "$MOCK_DRAFT_GATE.ready" ]; then rc=1
  elif ! "$bounded" 1 /bin/bash "$bin" --drop sync-output || ! no_draft; then rc=1
  elif ! AUTODREAM_SKILL_DRAFTS_MAX=0 "$bounded" 1 /bin/bash "$bin" "$day" > "$out.cleanup"; then rc=1
  fi
  touch "$MOCK_DRAFT_GATE"
  wait "$pid" && [ "$rc" = 0 ] && stats 1 0 0 1 && [ -f "$drafts/another-skill/SKILL.md" ] || return 1
  python3 -c '
import fcntl, subprocess, sys
with open(sys.argv[1]) as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    result = subprocess.run(["/bin/bash", sys.argv[2], "--drop", "another-skill"], capture_output=True, timeout=1)
    assert result.returncode == 2 and b"publishing" in result.stderr, result
' "$drafts/.lock" "$bin" && [ -f "$drafts/another-skill/SKILL.md" ]
}

test_same_name_in_distinct_scopes() {
  setup scoped
  {
    candidate sync-output "$hash"
    candidate sync-output "$hash" | jq -c '.scope = "my-repo"'
    candidate sync-output "$hash" | jq -c '.scope = "My.Repo"'
  } > "$rows"
  run && stats 3 0 0 3 || return 1
  [ "$(jq -r .scope "$drafts/sync-output/MANIFEST.json")" = global ] &&
    [ "$(jq -r .scope "$drafts/sync-output--my-repo/MANIFEST.json")" = my-repo ] || return 1
  local directory listing
  listing=$(/bin/bash "$bin" --list) || return 1
  directory=$(awk -F '\t' '$4 == "My.Repo" { print $1 }' <<< "$listing")
  run && stats 0 3 0 3 && [ -n "$directory" ] &&
    [ "$(cut -f1 <<< "$listing")" = "$(printf 'sync-output\nsync-output--my-repo\n%s' "$directory")" ] &&
    /bin/bash "$bin" --drop "$directory" && [ ! -e "$drafts/$directory" ] &&
    /bin/bash "$bin" --drop sync-output--my-repo &&
    [ ! -e "$drafts/sync-output--my-repo" ] && [ -f "$drafts/sync-output/SKILL.md" ]
}

test_publication_ledger_is_idempotent_and_scoped() {
  setup published
  local key=sync-output--my-repo ledger="$drafts/published.txt"
  printf 'plug:sync-output\tGlobal skill\n' > "$fd/skills-inventory.txt"
  mkdir -p "$AGENTS_SKILLS_DIR/sync-output" "$CLAUDE_SKILLS_DIR/sync-output"
  candidate sync-output "$hash" | jq -c '.scope = "my-repo"' > "$rows"
  run && stats 1 0 0 1 && [ -f "$drafts/$key/SKILL.md" ] || return 1
  /bin/bash "$bin" --published "$key" && /bin/bash "$bin" --published "$key" || return 1
  [ ! -e "$drafts/$key" ] && [ "$(cat "$ledger")" = "$key" ] || return 1
  candidate sync-output "$hash" | jq -c '.scope = "another-repo"' >> "$rows"
  candidate sync-output "$hash" >> "$rows"
  run && stats 1 2 0 3 && reason published 1 && reason installed 1 &&
    [ ! -e "$drafts/$key" ] && [ -f "$drafts/sync-output--another-repo/SKILL.md" ] &&
    [ "$(wc -l < "$MOCK_DRAFT_LOG" | tr -d ' ')" = 2 ]
}

test_publication_while_a_draft_is_building() {
  setup live-publication
  export MOCK_DRAFT_GATE="$out.release" AUTODREAM_SKILL_DRAFT_TIMEOUT=10
  /bin/bash "$bin" "$day" > "$out" 2> "$out.err" &
  local pid=$! rc=0 n=0
  while [ ! -f "$MOCK_DRAFT_GATE.ready" ] && kill -0 "$pid" 2>/dev/null && [ "$n" -lt 150 ]; do
    sleep 0.02; n=$((n + 1))
  done
  if [ ! -f "$MOCK_DRAFT_GATE.ready" ] || ! /bin/bash "$bin" --published sync-output; then rc=1; fi
  touch "$MOCK_DRAFT_GATE"
  wait "$pid" && [ "$rc" = 0 ] && stats 0 1 0 1 && reason published 1 && no_draft &&
    grep -Fxq sync-output "$drafts/published.txt"
}

test_draft_stays_outside_harness_roots() {
  setup isolation
  run && stats 1 0 0 1 && [ -s "$drafts/sync-output/SKILL.md" ] || return 1
  [ "$(find "$HOME" -name SKILL.md | wc -l | tr -d ' ')" = 0 ] &&
    [ "$(python3 -c 'from pathlib import Path; import sys; print(oct(Path(sys.argv[1]).stat().st_mode & 0o777), oct(Path(sys.argv[2]).stat().st_mode & 0o777))' "$drafts/sync-output/SKILL.md" "$drafts/sync-output/scripts/sync.sh")" = '0o600 0o700' ]
}

test_bounds_and_order() {
  setup bounds
  local item p h entries n
  entries=$(jq -c '.evidence' "$rows")
  for n in 2 3 4 5; do
    p="$transcript.$n"
    printf '{"type":"user","message":{"content":"fixture %s"}}\n' "$n" > "$p"
    h=$(printf '%s' "$p" | shasum -a 1 | cut -c1-12)
    printf '%s\n' "$p" >> "$AUTODREAM_DIR/findings/$past/sessions.txt"
    printf '%s\tclaude\n' "$h" >> "$AUTODREAM_DIR/findings/$past/sessions-source.txt"
    entries=$(jq -c --arg h "$h" --arg d "$past" '. + [{date:$d,hash:$h}]' <<< "$entries")
  done
  python3 -c 'import json; print("\n".join(json.dumps({"type":"user","message":{"content":"x"*550}}) for _ in range(800)))' >> "$transcript"
  item=$(jq -c --argjson evidence "$entries" '.evidence = $evidence' "$rows")
  { printf '%s\n' "$item"; candidate another-skill "$hash"; } > "$rows"
  AUTODREAM_SKILL_DRAFTS_MAX=1 AUTODREAM_SKILL_DRAFT_MODEL=fixture-model AUTODREAM_SLIM_FULL=1 run && stats 1 0 0 2 &&
    [ "$(cat "$MOCK_DRAFT_LOG")" = 'sync-output 3 fixture-model' ] && [ ! -e "$drafts/another-skill" ]
}

run_case test_malformed_line
run_case test_unconfined
run_case test_unconfined_reports_once
run_case test_reworded_candidate_keeps_its_draft
run_case test_longest_valid_candidate_keeps_a_readable_manifest
run_case test_frontmatter_names_the_skill
run_case test_repository_skill_counts_as_installed
run_case test_repository_skill_installed_while_a_draft_is_building
run_case test_scope_with_a_line_separator_is_malformed
run_case test_worklist_hash_matches_session_hash
run_case test_window_off_keeps_the_whole_transcript
run_case test_decline_or_drop_while_a_draft_is_building
run_case test_expired_decline_does_not_block
run_case test_partial_confinement_counts
run_case test_retains_command_after_long_metadata
run_case test_dense_transcript_keeps_both_ends
run_case test_normalizes_and_windows_evidence
run_case test_bad_source_or_preprocessing_fails_closed
run_case test_unknown_evidence
run_case test_unreadable_worklist
run_case test_bad_items_leave_three_usable_transcripts
run_case test_changed_snapshot_refuses_otherwise_usable_evidence
run_case test_missing_or_linked_transcript
run_case test_slim_failure
run_case test_transcript_that_cannot_fit_reports_the_cap
run_case test_worker_failure
run_case test_worker_warning_keeps_only_stderr_tail
run_case test_answer_shape_or_name
run_case test_answer_paths
run_case test_answer_limits_and_encoding
run_case test_inventory_line_with_description
run_case test_credential_text
run_case test_bypass_text
run_case test_script_syntax
run_case test_script_warning_omits_answer_source
run_case test_publish_failure
run_case test_same_evidence
run_case test_replace_evidence
run_case test_decline_is_scoped
run_case test_transcript_that_fits_is_whole
run_case test_declined_or_installed
run_case test_unknown_exclusions_suppress_drafts
run_case test_cleanup_spares_only_locked_stages
run_case test_stage_cleanup_continues_after_delete_failure
run_case test_interrupted_stage
run_case test_drop_refusals
run_case test_drop_while_building_and_publishing
run_case test_same_name_in_distinct_scopes
run_case test_publication_ledger_is_idempotent_and_scoped
run_case test_publication_while_a_draft_is_building
run_case test_draft_stays_outside_harness_roots
run_case test_bounds_and_order
printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
