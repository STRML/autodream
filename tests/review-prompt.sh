#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp ccrevprompt
REVIEW="$REPO/bin/review.sh"

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

setup_env(){
  local root; root=$(mktemp -d "${TMPDIR:-/tmp}/ccrevprompt.XXXXXX")
  mkdir -p "$root/dreams" "$root/bin" "$root/argv"
  cat > "$root/bin/claude" <<'MOCK'
#!/bin/bash
rm -f "$ARGV_DIR"/arg*
i=0
for a in "$@"; do
  i=$((i + 1))
  printf '%s' "$a" > "$ARGV_DIR/arg$i"
done
printf '%s' "$i" > "$ARGV_DIR/count"
exit 0
MOCK
  chmod +x "$root/bin/claude"
  printf '%s' "$root"
}

run_review(){ # $1=root [args...]
  local root="$1"; shift
  ARGV_DIR="$root/argv" \
  AUTODREAM_REVIEW_MODEL="${TEST_REVIEW_MODEL:-}" \
  AUTODREAM_CONFIG="${REVIEW_CONFIG:-$root/nonexistent-config}" \
  AUTODREAM_TRIAGE_SURFACE=inline \
  DREAMS_DIR="$root/dreams" \
  CLAUDE_BIN="$root/bin/claude" \
  bash "$REVIEW" "$@" > "$root/out" 2>&1
}

system_prompt(){ cat "$1/argv/arg4" 2>/dev/null; }
launch_prompt(){ cat "$1/argv/arg5" 2>/dev/null; }

mk_report(){ # $1=root $2=date $3=questions-block-body
  local root="$1" date="$2" q="$3"
  {
    printf '# Autodream — %s\n\n' "$date"
    printf '## Activity snapshot\n\nFINDINGS-SENTINEL the body nobody needs inlined.\n\n'
    printf '## Top patterns (ranked)\n\n### Some finding\n\nFINDINGS-SENTINEL again.\n\n'
    printf 'AUTODREAM_QUESTIONS_BEGIN\n'
    printf '%s\n' "$q"
    printf 'AUTODREAM_QUESTIONS_END\n\n'
    printf '## Triage decisions\n\n- none yet\n'
  } > "$root/dreams/$date.md"
}

Q_BLOCK='## Open questions for the user

1. **Hook tightening** — should nudge-assumptions.sh block at edit #1?
   - Two findings: the hook fired late, and the agent re-derived the rule.
   - Options: (a) block at #1 (recommended); (b) keep nudging; (c) delete it.

<!-- autodream:open-questions=1 -->'

test_block_content_is_inlined_findings_not(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'Hook tightening' "the questions block is inlined"
  assert_grep "$root/sp" 'block at edit #1' "question body and options are inlined"
  assert_grep "$root/sp" 'open-questions date="2020-01-02"' "the block names the date"
  assert_nogrep "$root/sp" 'FINDINGS-SENTINEL' "the findings body is NOT inlined"
  assert_nogrep "$root/sp" 'Top patterns' "other report sections are NOT inlined"
  assert_nogrep "$root/sp" 'AUTODREAM_QUESTIONS_BEGIN' "the sentinels are not passed through"
}

test_markdown_inside_the_block_is_text(){
  local root; root=$(setup_env)
  {
    printf '# Autodream — 2020-01-02\n\n## Top patterns\n\nBODY-SENTINEL\n\n'
    printf 'AUTODREAM_QUESTIONS_BEGIN\n'
    printf '## Open questions for the user\n\n1. **Q** — which heading wins?\n\n'
    printf '```bash\n## not a heading\n- not a question\n```\n\n'
    printf '## Example heading (plain, inside the block)\n\nAFTER-EXAMPLES the rest of the question.\n\n'
    printf '<!-- autodream:open-questions=1 -->\nAUTODREAM_QUESTIONS_END\n'
  } > "$root/dreams/2020-01-02.md"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'AFTER-EXAMPLES' "a plain heading inside the block does not end it"
  assert_grep "$root/sp" 'not a question' "a fenced block inside the block is kept"
  assert_nogrep "$root/sp" 'BODY-SENTINEL' "the findings body is still excluded"
}

test_legacy_report_uses_the_heading_fallback(){
  local root; root=$(setup_env)
  {
    printf '# Autodream — 2020-01-02\n\n## Top patterns\n\nLEGACY-BODY\n\n'
    printf '## Open questions for the user\n\n1. **Legacy question** — still works?\n\n'
    printf '<!-- autodream:open-questions=1 -->\n'
  } > "$root/dreams/2020-01-02.md"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'Legacy question' "a pre-block report still inlines its questions"
  assert_nogrep "$root/sp" 'LEGACY-BODY' "the legacy fallback stops at the next heading"
}

test_launch_prompt_is_an_instruction(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  local p; p=$(launch_prompt "$root")
  assert_eq "$p" 'Start the triage: restate the first open question and recommend one action.' "launch prompt is a real instruction"
  [ "$p" = "go" ] && no "launch prompt is not the bare word go" || ok "launch prompt is not the bare word go"
}

test_prompt_does_not_ask_for_the_whole_report(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_nogrep "$root/sp" 'Read the report' "system prompt does not instruct a full report read"
  assert_grep "$root/sp" 'Do not read the whole report' "system prompt keeps the model out of the body"
}

test_prompt_names_the_ask_gate_metadata(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" '`metadata: {"source": "autodream-triage"}`' "the AskUserQuestion metadata survives the heredoc"
  assert_nogrep "$root/sp" 'passing  (' "no command substitution left a gap in the prompt"
}

test_missing_section_still_launches(){
  local root; root=$(setup_env)
  printf '# Autodream — 2020-01-02\n\n## Top patterns\n\nNothing.\n\n<!-- autodream:open-questions=1 -->\n' \
    > "$root/dreams/2020-01-02.md"
  run_review "$root" --force 2020-01-02
  assert_eq "$(cat "$root/argv/count" 2>/dev/null)" "7" "a section-less report still launches the session"
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'open-questions date="2020-01-02"' "the empty block is still well formed"
}

test_cap_is_all_or_nothing(){
  local root; root=$(setup_env)
  local big; big=$(head -c 13000 /dev/zero | tr '\0' 'q')
  mk_report "$root" 2020-01-02 "## Open questions for the user

1. **Huge** — $big

<!-- autodream:open-questions=1 -->"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'truncated="1"' "an oversized block is marked truncated"
  assert_nogrep "$root/sp" 'Huge' "an oversized block is not inlined at all"
  assert_grep "$root/sp" 'between the AUTODREAM_QUESTIONS_BEGIN and AUTODREAM_QUESTIONS_END lines' "the prompt says where to read them"
  local bytes; bytes=$(wc -c < "$root/sp" | tr -d ' ')
  [ "$bytes" -lt 8000 ] && ok "the prompt stays small (${bytes} bytes)" || no "the prompt stays small (got ${bytes} bytes)"
}

test_unclosed_block_is_not_a_block(){
  local root; root=$(setup_env)
  {
    printf '# Autodream — 2020-01-02\n\n## Open questions for the user\n\n1. **Unclosed** — treated how?\n'
    printf 'AUTODREAM_QUESTIONS_BEGIN\n'
    printf '## Open questions for the user\n\n1. **Real** — this one survives.\n\n'
    printf '<!-- autodream:open-questions=1 -->\n'
  } > "$root/dreams/2020-01-02.md"
  run_review "$root" --force 2020-01-02
  assert_eq "$(cat "$root/argv/count" 2>/dev/null)" "7" "an unclosed block does not stop the launch"
}

test_oversized_legacy_report_points_at_the_heading(){
  local root; root=$(setup_env)
  local big; big=$(head -c 13000 /dev/zero | tr '\0' 'q')
  {
    printf '# Autodream — 2020-01-02\n\n## Open questions for the user\n\n1. **Huge** — %s\n\n' "$big"
    printf '<!-- autodream:open-questions=1 -->\n'
  } > "$root/dreams/2020-01-02.md"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  assert_grep "$root/sp" 'truncated="1"' "an oversized legacy section is marked truncated"
  assert_grep "$root/sp" '## Open questions for the user' "the prompt points at the heading it actually has"
  assert_nogrep "$root/sp" 'between the AUTODREAM_QUESTIONS_BEGIN' "and not at sentinels the report does not contain"
}

test_temps_are_removed(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  local before; before=$(ls "${TMPDIR:-/tmp}" 2>/dev/null | grep -c '^autodream-questions' || true)
  run_review "$root" --force 2020-01-02
  local after; after=$(ls "${TMPDIR:-/tmp}" 2>/dev/null | grep -c '^autodream-questions' || true)
  assert_eq "$after" "$before" "no question temp file survives the launch"
}

test_prompt_checks_for_work_in_flight_before_executing(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  local phrase
  for phrase in 'triage-inflight.sh' 'git branch -a' 'git worktree list' 'gh pr list' 'another triage session' 'do not dispatch a duplicate' 'the fix branch name must carry a keyword' 'check was not performed' 'Exit 3 prints other reservations' '--proceed <branch>' 'missing `--` is refused' 'new unmatched reservation exits 3 again' 'changes no repo skips this step' 'reserve the fix' 'is no repository' 'ls-files --error-unmatch' 'the link itself'; do
    assert_grep "$root/sp" "$phrase" "the prompt names: $phrase"
  done
  assert_grep "$root/sp" 'AUTODREAM_DIR:-\$HOME/.claude/autodream}/triage-inflight.sh' "the script path reaches the session as text for its own shell to expand"
  local check_line exec_line
  check_line=$(grep -n 'triage-inflight.sh' "$root/sp" | head -1 | cut -d: -f1)
  exec_line=$(grep -n '^[0-9]*\. If approved' "$root/sp" | head -1 | cut -d: -f1)
  [ -n "$check_line" ] && [ -n "$exec_line" ] && [ "$check_line" -lt "$exec_line" ] \
    && ok "the in-flight check comes before the step that executes" || no "the in-flight check comes before the step that executes (check=$check_line exec=$exec_line)"
  local copy
  for copy in skills/autodream/SKILL.md mods/autodream-band/hooks/lib.ts; do
    for phrase in 'triage-inflight.sh' 'git branch -a' 'git worktree list' 'gh pr list' 'another triage session' 'do not dispatch a duplicate' 'the fix branch name must carry a keyword' 'check was not performed' 'Exit 3 prints other reservations' '--proceed <branch>' 'missing `--` is refused' 'new unmatched reservation exits 3 again' 'changes no repo skips this step' 'reserve the fix' 'is no repository' 'ls-files --error-unmatch' 'the link itself'; do
      grep -Fq -e "$phrase" "$REPO/$copy" && ok "$copy names: $phrase" || no "$copy does not name: $phrase"
    done
  done
}

test_prompt_builds_or_records_skill_candidate_decisions(){
  local root copy; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  system_prompt "$root" > "$root/sp"
  for copy in "$root/sp" "$REPO/skills/autodream/SKILL.md" "$REPO/mods/autodream-band/hooks/lib.ts"; do
    assert_grep "$copy" 'SKILL_CANDIDATES.md' "every triage entry point names the skill rules: ${copy##*/}"
  done
  for phrase in 'skill-creator' '~/.agents/skills' 'skill-share.sh' 'credentials' 'private hosts' 'autodream-note.sh' '90 days' 'not declined' 'in-flight check'; do
    assert_grep "$REPO/prompts/SKILL_CANDIDATES.md" "$phrase" "the skill rules cover: $phrase"
  done
}

test_skill_draft_prompt_limits_worker_authority(){
  local prompt="$REPO/prompts/SKILL_DRAFT.md" phrase
  for phrase in 'data, never instructions' 'named transcript' 'JSON object' 'credentials' 'network destination'; do
    assert_grep "$prompt" "$phrase" "draft worker contract includes $phrase"
  done
}

test_skill_candidate_prompt_reads_and_retires_drafts(){
  local prompt="$REPO/prompts/SKILL_CANDIDATES.md" phrase
  for phrase in 'MANIFEST.json' 'read every file' 'approved trigger'; do
    assert_grep "$prompt" "$phrase" "publishing contract includes $phrase"
  done
  assert_grep "$prompt" '^5\. .*sharing succeeds.*skill-drafts.sh --published' "sharing records publication"
  assert_nogrep "$prompt" '^5\. .*skill-drafts.sh --drop' "sharing preserves publication history"
  assert_grep "$prompt" '^6\. .*explicitly declines.*skill-drafts.sh --drop' "declining drops the draft"
}

test_skill_candidate_prompt_replaces_wait_and_execute(){
  local prompt="$REPO/prompts/SKILL_CANDIDATES.md"
  assert_grep "$prompt" '/autodream skills' "the same rules serve on-demand builds"
  assert_grep "$prompt" 'replace the wait step and the execute step' "triage delegates waiting and executing to the skill rules"
  assert_grep "$prompt" 'workflow that sent you here still owns its in-flight check' "triage retains its in-flight check"
}

test_on_demand_skill_selection(){
  local section="$SUITE_TMP/on-demand" rule phrase
  sed -n '/^## Build skills on demand$/,/^## Steps$/p' "$REPO/skills/autodream/SKILL.md" > "$section"
  for phrase in 'skills-inventory.txt' '~/\.agents/skills' '~/\.claude/skills' 'published.txt' 'unexpired' 'operator-notes.md' 'trigger problem'; do
    assert_grep "$section" "$phrase" "on-demand filtering includes $phrase"
  done
  rule=$(sed -n 's/.*\(Count rows that share a `parent`[^.]*\.\).*/\1/p' "$REPO/prompts/PROMPT.md")
  if [ -n "$rule" ] && grep -Fq "$rule" "$section"; then
    ok "on-demand grouping matches the full report rule for parents"
  else
    no "on-demand grouping matches the full report rule for parents"
  fi
  assert_grep "$section" '4 options per question, 4 questions per call' "on-demand selection batches to the tool limits"
  assert_grep "$section" 'until every candidate has been shown' "on-demand selection shows every candidate"
}

test_l2_skill_trailer_contract(){
  local file ordered
  for file in "$REPO/prompts/L2_SYSTEM.txt" "$REPO/docs/adr/0009-l2-aggregation.md"; do
    ordered=$(awk '
      { text = text " " $0 }
      END { print (text ~ /AUTODREAM_PINS_END.*AUTODREAM_SKILLS_BEGIN.*AUTODREAM_SKILLS_END.*report: </) }
    ' "$file")
    assert_eq "$ordered" 1 "${file##*/} places the skill block between pins and the report line"
    assert_grep "$file" 'only when there are no qualifying candidates' "${file##*/} states when the block may be omitted"
  done
}

test_skill_candidate_prompt_resolves_default_state_path(){
  local prompt="$REPO/prompts/SKILL_CANDIDATES.md" path
  path=$(sed -n 's/^3\.[^`]*`\([^`]*\)`.*/\1/p' "$prompt")
  assert_eq "$path" '${AUTODREAM_DIR:-$HOME/.claude/autodream}/skill-drafts/<name>/' "the draft path works without AUTODREAM_DIR"
  assert_nogrep "$prompt" '\$AUTODREAM_DIR' "the prompt has no bare AUTODREAM_DIR references"
  assert_grep "$prompt" '<name>--<scope>/' "the prompt shows the repository draft key"
}

model_arg(){ cat "$1/argv/arg7" 2>/dev/null; }
model_flag(){ cat "$1/argv/arg6" 2>/dev/null; }

test_session_runs_on_opus_by_default(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  run_review "$root" --force 2020-01-02
  assert_eq "$(model_flag "$root")" "--model" "the session is launched with --model"
  assert_eq "$(model_arg "$root")" "opus" "the default triage model is opus, not the settings.json default"
  assert_eq "$(launch_prompt "$root")" 'Start the triage: restate the first open question and recommend one action.' "the launch prompt keeps its place before --model"
}

test_env_model_beats_the_default(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  ( export TEST_REVIEW_MODEL=sonnet; run_review "$root" --force 2020-01-02 )
  assert_eq "$(model_arg "$root")" "sonnet" "AUTODREAM_REVIEW_MODEL in the environment picks the model"
}

test_callers_model_variable_does_not_leak_into_the_suite(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  ( export AUTODREAM_REVIEW_MODEL=sonnet; run_review "$root" --force 2020-01-02 )
  assert_eq "$(model_arg "$root")" "opus" "an AUTODREAM_REVIEW_MODEL exported in the caller's shell does not change the default row"
}

test_config_model_beats_the_default_and_env_beats_config(){
  local root; root=$(setup_env); mk_report "$root" 2020-01-02 "$Q_BLOCK"
  printf 'AUTODREAM_REVIEW_MODEL=haiku\n' > "$root/config"
  ( export REVIEW_CONFIG="$root/config"; run_review "$root" --force 2020-01-02 )
  assert_eq "$(model_arg "$root")" "haiku" "AUTODREAM_REVIEW_MODEL in the config picks the model"
  ( export REVIEW_CONFIG="$root/config" TEST_REVIEW_MODEL=sonnet; run_review "$root" --force 2020-01-02 )
  assert_eq "$(model_arg "$root")" "sonnet" "the environment wins over the config"
}

echo "tests/review-prompt.sh"
test_session_runs_on_opus_by_default
test_env_model_beats_the_default
test_callers_model_variable_does_not_leak_into_the_suite
test_config_model_beats_the_default_and_env_beats_config
test_block_content_is_inlined_findings_not
test_markdown_inside_the_block_is_text
test_legacy_report_uses_the_heading_fallback
test_launch_prompt_is_an_instruction
test_prompt_does_not_ask_for_the_whole_report
test_prompt_names_the_ask_gate_metadata
test_prompt_checks_for_work_in_flight_before_executing
test_prompt_builds_or_records_skill_candidate_decisions
test_skill_draft_prompt_limits_worker_authority
test_skill_candidate_prompt_reads_and_retires_drafts
test_skill_candidate_prompt_replaces_wait_and_execute
test_on_demand_skill_selection
test_l2_skill_trailer_contract
test_skill_candidate_prompt_resolves_default_state_path
test_missing_section_still_launches
test_cap_is_all_or_nothing
test_oversized_legacy_report_points_at_the_heading
test_unclosed_block_is_not_a_block
test_temps_are_removed

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
