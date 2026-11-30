# Redesign: skill candidates, after gate rounds 1 to 4

| Group | Findings (round) | Mistake behind them | Design change that rules the group out |
|---|---|---|---|
| Parser | empty YAML descriptions (1, 2, 3, 4), non-ASCII descriptions refused (4) | `skill-share.sh` hand-parsed YAML | the parser is deleted. It checks that SKILL.md exists. Frontmatter belongs to the harness and its linters |
| Unknown read as data | elided chunks (1), failed pipeline (1), unreadable rollup (1), days without rollup (1), report day skipped as zero (2) | a missing input looked like an empty one | a day with no readable rollup contributes no rows and its sessions are unmeasured; a read error or failed pipeline exits 1; a partial chunked session is unmeasured |
| Stale table | stale file left behind (1, 2) | cleanup failure ignored | run.sh checks the file is gone, writes `procedures: stale` and returns; the prompt says to ignore the file then |
| Triage text | picks hide the report (1, 2), step conflict (1), other entry points (1) | one workflow copied into several prompts | one file, `prompts/SKILL_CANDIDATES.md`, read by all three entry points |
| Citations | a past hash masks others (1, 2) | a global exemption | exempt only inside Skill candidates |
| Links | link spelling (1), unreadable directories (1) | compared text, trusted an empty glob | compare resolved directories; unreadable directories exit 2 |
| Test | unwritable directory not exercised (1) | wrong fixture | chmod 555 fixture |

## Failure matrix

| state or input | what the operation does | how it can fail | what the caller is told |
|---|---|---|---|
| SKILL.md missing | no link | an empty skill is linked | exit 1, the missing file named |
| SKILL.md present, any content | links | none here: content is the harness's | shared |
| target already resolves to the skill | nothing | a second link | already shared, exit 0 |
| target is another link or directory | nothing | overwrite | exit 1, untouched |
| directory unreadable in --check | nothing listed | reads as clean | exit 2, named |
| name with slash, dot-dot or leading dot | nothing | a write outside the directory | exit 2 |
| procedures row with a past worker | joined to its own date's rollup | counted as two sessions | parent column filled |
| day without a rollup | no rows, sessions unmeasured | advisor rows counted | unfiltered and unmeasured in run-stats |
| stale table cannot be removed | return early | L2 reads old rows | `procedures: stale` and a warning |
| collection pipeline fails | exit 1, no table | an empty table as success | `procedures: failed` and a warning |
| session absent from its day's rollup | no rows, unmeasured | an advisor counted from an old rollup | unmeasured |
| the skill directory is reached through a symlink | link from the resolved directory, then resolve it | a dangling link | exit 1 |
| the report itself | always continues | an optional table kills the nightly report | the run-stats line and a warning, exit 0 |
