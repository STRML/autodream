Sessions from this source ran under OpenAI Codex (`codex`). When you propose a remedy for a
finding whose evidence is a `codex` session, these are the surfaces that exist:

- `sandbox_friction` — Codex has no `settings.json`. Sandbox policy, approval policy,
  and reviewer settings live in `~/.codex/config.toml` (`sandbox_mode`,
  `approval_policy`, `approvals_reviewer`), and command allow/prompt/forbid rules
  live in `.rules` execpolicy files under `~/.codex/rules/` (such as
  `~/.codex/rules/default.rules` using `prefix_rule(pattern=[...], decision="allow")`)
  or project `.rules` files. Read the refusal or guardian denial in the transcript
  before proposing a rule.
- `missed_skill` — a trigger phrase in the skill's `SKILL.md` frontmatter
  `description`. User skills live under `~/.codex/skills/` and `~/.agents/skills/`.
  Built-in system skills (`~/.codex/skills/.system/`) and plugin skills
  (`~/.codex/plugins/`) are not listed in `skills-inventory.txt`, so reconcile against
  the session's `<skills_instructions>` block before claiming a skill is missing.
- `memory_miss` — a Mnemopi pin written to `pins.jsonl` and applied by
  `bin/apply-pins.sh`. Set `"harness": "codex"` when the finding applies only to
  Codex; omit `harness` for cross-harness behavior. Durable rules belong in
  `AGENTS.md` rather than Codex's separate memory store.
- `compliance_failure` — cite `~/.codex/AGENTS.md` or the project's `AGENTS.md`
  (and any linked instruction files they point to, such as `~/.claude/CLAUDE.md` or
  project `CLAUDE.md` when configured as fallback).

Some Codex transcripts are subagent or guardian sidechains rather than primary user
sessions: `session_meta.payload.source` is an object with a `subagent` key (such as
`{"subagent":{"other":"guardian"}}`, automated approval review). The sidecar marks
these `isSidechain: true`.
