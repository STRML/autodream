# Nightly skill drafts and on-demand builds

Status: accepted · Date: 2026-11-30 · Code: `bin/run.sh`, `bin/skill-drafts.sh`, `bin/skill-drafts.py`, `prompts/SKILL_DRAFT.md`

## Context

The procedure rollup proposes recurring work for a skill. Preparing a draft during the night gives Sam a concrete artifact to read when deciding which skills to publish.

## Decision

L2 emits candidates as a structured trailer. After delivering a complete report, the runner writes the candidate file with one rename. A rebuild retires the previous candidate file when it moves the old report aside or publishes a no-sessions stub. Drafting runs after delivery, notifications, archiving, and triage. A missing procedure measurement leaves the candidate file available for inspection and suppresses draft workers.

The helper resolves date and hash pairs through each day's runner-owned `sessions.txt` and looks up the harness in `sessions-source.txt`. Before L1 runs, the runner snapshots both ledger digests for the 14-day evidence window. A digest mismatch fails the candidate. The helper counts missing or unreadable evidence and tries the remaining items in order until it has up to three usable transcripts. It normalizes each transcript through the source adapter when required and applies the evidence day's session window. A missing or unavailable skill inventory, or unreadable operator notes, leave drafting unmeasured. A decline note names a project candidate as `<name>--<scope>` with the scope written out. L2 can build that key too, so the report and the helper skip the same candidates. Each candidate gets at most one worker. The worker starts in the runner's work dir, and the runner wipes that dir's session bucket after drafting (ADR 0011). Each worker requires the L1 confinement probe and the Claude engine prefix. A confinement refusal counts as a failure, stops the batch, and prints `skill_drafts: unconfined` as the last status line. The manifest records the candidate's name, scope, trigger, steps, and script. A change to any of them produces a new draft. The worker writes JSON in its own stage. On worker failure, the warning includes up to the last 2,000 characters of stderr captured outside that stage. The helper validates the answer, checks script syntax without executing it, and creates a separate directory for publication.

The drafts root sits outside the harness skill roots. Global drafts use the skill name as their directory key. Repository drafts append `--<scope>`. A scope outside the skill name grammar uses a tilde followed by its SHA-256 digest. Listings show the directory key and original scope. A lock covers publication, stage cleanup, and draft retirement. `--published KEY` records one key per line in `published.txt` with one rename before retiring the draft. Future runs skip the recorded key. `--published` and `--drop` return exit 2 if the lock is busy. Initial draft creation renames the staged directory. Replacing a nonempty draft uses an atomic directory exchange on macOS or Linux, which preserves the old draft if the exchange fails. Each hidden stage records its owner's PID and start time. Cleanup reclaims stages whose PID has exited or now belongs to a newer process. A removal failure warns and cleanup continues.

## Transcript window

The first shape keeps the whole day when it fits. The next keeps up to 240 head lines and 200 tail lines at 2,500 characters per line. If the result reaches 256 KiB, the helper tries smaller shapes until the full output, including both ends and any elision marker, fits below the cap. A transcript that exceeds the cap at every shape is unusable. A procedure seen only in the elided middle reaches the worker through the candidate steps alone.

## Consequences

`/autodream skills` reads existing draft, candidate, and procedure files. It starts no dream. Triage checks every file of a picked draft before publishing the corrected skill. Successful sharing records publication. An explicit decline drops the draft and records a temporary operator note. The automated suites use a fake engine and a fake confinement executable. A real confined Claude call with the fixture transcript remains a separate verification step.
