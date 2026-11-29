Sessions from this source ran under Antigravity (`agy`). When you propose a remedy for a
finding whose evidence is an `agy` session, these are the surfaces that exist:

- `sandbox_friction` — `permissions.allow` / `permissions.deny` / `permissions.ask`,
  `toolPermission`, `trustedWorkspaces`, and `allowNonWorkspaceAccess` in
  `~/.gemini/antigravity-cli/settings.json`.
- `missed_skill` — a trigger phrase in the skill's `SKILL.md` frontmatter `description`.
  Skills live under `~/.gemini/skills/`, `~/.agents/skills/`, and
  `~/.gemini/antigravity-cli/builtin/skills/`.
- `memory_miss` — a Mnemopi pin, written to `pins.jsonl` and applied by
  `bin/apply-pins.sh`.
- `compliance_failure` — cite `~/.gemini/GEMINI.md` (user global rules) or the
  project's `GEMINI.md` / `CLAUDE.md` / `AGENTS.md`.

Subagent and nested `agy` conversations are recorded in
`~/.gemini/antigravity-cli/conversation_summaries.db` with `parent_conversation_id` set
or `nesting_depth > 0`; `stats.sh` marks those transcripts `isSidechain: true`.
