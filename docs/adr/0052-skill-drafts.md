# Nightly skill drafts and on-demand builds

Status: accepted · Date: 2026-11-30 · Code: `bin/run.sh`, `bin/skill-drafts.sh`, `bin/skill-drafts.py`, `prompts/SKILL_DRAFT.md`

## Context

The procedure rollup proposes recurring work for a skill. Preparing a draft during the night gives Sam a concrete artifact to read when deciding which skills to publish.

## Decision

L2 emits candidates as a structured trailer. After delivering a complete report, the runner writes the candidate file with one rename. A rebuild retires the previous candidate file when it moves the old report aside or publishes a no-sessions stub. Drafting runs after delivery, notifications, archiving, and triage. A missing procedure measurement leaves the candidate file available for inspection and suppresses draft workers.

The helper resolves date and hash pairs through each day's runner-owned `sessions.txt` and looks up the harness in `sessions-source.txt`. Before L1 runs, the runner snapshots both ledger digests for the 14-day evidence window. A digest mismatch fails the candidate. The helper counts missing or unreadable evidence and tries the remaining items in order until it has up to three usable transcripts. It normalizes each transcript through the source adapter when required and applies the evidence day's session window. When the run had the window off (`session_window: off` in `run-stats.txt`, or `AUTODREAM_WINDOW=0`), it reads the whole transcript. The exclusion checks below decide which candidates reach a worker. A decline note names a project candidate as `<name>--<scope>` with the scope written out. L2 can build that key too, so the report and the helper skip the same candidates. Each candidate gets at most one worker. The worker starts in the runner's work dir, and the runner wipes that dir's session bucket after drafting (ADR 0011). Each worker requires the L1 confinement probe and the Claude engine prefix. A confinement refusal counts as a failure, stops the batch, and prints `skill_drafts: unconfined` as the last status line. The manifest records the candidate's name, scope, trigger, steps, and script. The worker writes JSON in its own stage. On worker failure, the warning includes up to the last 2,000 characters of stderr captured outside that stage. The helper validates the answer, requires exactly one frontmatter `name` line that names the candidate, checks script syntax without executing it, and creates a separate directory for publication.

The drafts root sits outside the harness skill roots. Global drafts use the skill name as their directory key. Repository drafts append `--<scope>`. A scope outside the skill name grammar uses a tilde followed by its SHA-256 digest. Listings show the directory key and original scope. A lock covers publication, stage cleanup, and draft retirement. `--published KEY` records one key per line in `published.txt` with one rename before retiring the draft. Future runs skip the recorded key. `--published` and `--drop` return exit 2 if the lock is busy. Initial draft creation renames the staged directory. Replacing a nonempty draft uses an atomic directory exchange on macOS or Linux, which preserves the old draft if the exchange fails. The owner of a hidden stage holds a `flock(2)` lock on the stage directory for as long as it uses it. It creates and locks the stage under the draft lock, so cleanup never sees a live stage unlocked. Cleanup removes every stage it can lock, and any ledger temp file, because ledgers are written only under the draft lock. The kernel drops the lock when the owner dies, so no PID or start time is compared. A removal failure warns and cleanup continues.

## Exclusions

Drafting is unmeasured when an input it needs to refuse a candidate is missing. That covers a missing inventory, a missing or unreadable operator-notes file, and an inventory that lacks an adapter. The runner deletes the previous operator notes before it collects, and deletes a partial file when collection fails. When some adapters cannot list their skills, the inventory keeps the lists it has and names the others in a `# skills-inventory.txt unavailable from:` line. L2 can still use that list. The helper refuses it.

A repository candidate also counts as installed when its name exists in `.agents/skills` or `.claude/skills` of a repository its evidence sessions ran in. The helper asks the source adapter for each session's working directory, then checks that directory, its checkout root, and the main checkout of a worktree. The scope is a name written by L2 and is not matched against the path. A session with no known directory, or one that no longer exists, cannot rule the candidate out.

The helper checks published keys, installed names, declines, and drops before a worker starts and again under the draft lock before it publishes. Declines come from the report's `operator-notes.md` and from a fresh `vault-notes.sh collect` of the notes file, so a decline recorded while a worker runs is seen. The fresh collection skips the vault inbox and focus tags, since the inbox can wait on iCloud. `--drop KEY` appends the key to `dropped.txt`. A batch compares each key's count with the count it read at the start, so a drop cancels a draft in progress and has no effect on a later run.

## When a draft is replaced

A draft is current while its name, scope, and evidence set match the candidate. Trigger, steps, and script are left out of the comparison. L2 rewrites that text every night, and comparing it could spend up to five workers a night to replace drafts someone may be reading. The cost is that a real change to the steps reaches the draft only when the evidence changes too, or after `--drop`. New evidence for a procedure still produces a new draft. A candidate lists up to five evidence items and a draft uses the first three usable ones, so a different order of the same items can also produce one.

A step is at most 2,000 characters and a scope at most 255. JSON escapes one character into at most 12 bytes, so the largest manifest is about 200 KiB, under the 256 KiB read limit. A longer step or scope makes the candidate malformed.

## Interrupted runs

Before L2 starts, the runner writes `skill-drafts.pending` in the date's findings directory with one rename. It holds the ledger digests taken before L1, and L1 workers have exited by then. The runner removes it after it records a `skill_drafts:` line. A trigger that finds a complete report and a pending file sweeps leftover temp files, reads the candidates from `report.stdout` if they were never published, and runs the drafts with the saved digests. The report is not rebuilt. A stub night clears the file before it publishes, and a run with drafts off, stale candidates, or a report it cannot move aside does not write one. A report with no pending file starts no drafts, so reports from before this file existed stay as they are.

A run that stops before L2 records `skill_drafts: no report`, both on a deferral and on a fatal exit. When a fatal exit keeps an earlier complete report and its `run-stats.txt`, the earlier line stays.

## Transcript window

The first shape keeps the whole day when it fits. The next keeps up to 240 head lines and 200 tail lines at 2,500 characters per line. If the result reaches 256 KiB, the helper tries smaller shapes until the full output, including both ends and any elision marker, fits below the cap. A transcript that exceeds the cap at every shape is unusable. A procedure seen only in the elided middle reaches the worker through the candidate steps alone.

## Consequences

`/autodream skills` reads existing draft, candidate, and procedure files. It starts no dream. Triage checks every file of a picked draft before publishing the corrected skill. Successful sharing records publication. An explicit decline drops the draft and records a temporary operator note. The automated suites use a fake engine and a fake confinement executable. A real confined Claude call with the fixture transcript remains a separate verification step.
