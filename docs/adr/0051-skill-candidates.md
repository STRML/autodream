# Skill candidates from repeated procedures

## shared procedures become proposed skills, not automatic writes

Status: accepted · Date: 2026-11-30 · Code: `prompts/SESSION_TRIAGE.md`, `bin/procedures.sh`, `prompts/PROMPT.md`, `bin/review.sh`, `bin/skill-share.sh`

### Context

The existing skill signal only catches a procedure that already has a skill. Sessions repeated multi-step work, while the report could only suggest trigger changes or allowlist edits. Creating a skill directly from one session would mistake a one-off script for reusable practice and would skip Sam's review.

### Decision

L1 records up to five reusable procedures per session, with bounded names, goals, steps, counts and quoted commands. Chunk merging keeps first-seen order, sums `times` for matching names and caps the merged list at five. OMP advisor sidecars emit an empty list.

`procedures.sh` rebuilds the report date's TSV from validated 12-hex findings files in the trailing 14 report days. It joins each date's own rollup, so a past worker keeps its parent and eval-sandbox and advisor sessions are dropped. A chunked session with a chunk that omitted the field keeps its rows and is counted as unmeasured. It uses portable date helpers, reapplies field limits, escapes rows with jq `@tsv`, and publishes one same-directory rename. Missing report-day facets and unreadable JSON are measured as unknown. The runner removes a stale table first and records helper absence or failure without failing the report.

L2 clusters procedures by meaning. Two sessions, or three uses in one session, qualify a candidate. It checks the skills inventory and declined operator notes, then lists every qualifying candidate in one open question. Triage asks it as one multi-select question and builds each candidate Sam picks, with no cap and no second question (Sam, 2026-11-30). Approval stays because candidate text comes from transcripts, and a skill loads into every harness. Review bundles the skill's script, calls `skill-share.sh`, and reads the result back.

`~/.agents/skills` is canonical for Codex and OMP. Claude Code gets a relative link under `~/.claude/skills`. Sharing checks that SKILL.md exists and leaves its content to the harness linters, refuses unsafe names and existing conflicting paths, and reports link failures. `--check` lists skills present in one directory but missing from the other.

### Consequences

The TSV is derived state and can be rebuilt from retained findings. A missing facet never becomes a false zero. Candidate generation proposes work but does not create or edit a skill until Sam approves it. A shared skill has one source directory across harnesses.
