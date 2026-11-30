# Nightly skill drafts and on-demand builds

Status: accepted · Date: 2026-11-30 · Code: `bin/run.sh`, `bin/skill-drafts.sh`, `bin/skill-drafts.py`, `prompts/SKILL_DRAFT.md`

## Context

The procedure rollup proposes recurring work for a skill. Preparing a draft during the night gives Sam a concrete artifact to read when deciding which skills to publish.

## Decision

L2 emits candidates as a structured trailer. After delivering a complete report, the runner writes the candidate file with one rename. A rebuild retires the previous candidate file when it moves the old report aside or publishes a no-sessions stub. Drafting runs after delivery, notifications, archiving, and triage. A missing procedure measurement leaves the candidate file available for inspection and suppresses draft workers.

The helper resolves date and hash pairs through each day's runner-owned `sessions.txt` and looks up the harness in `sessions-source.txt`. Before L1 runs, the runner snapshots both ledger digests for the 14-day evidence window. Drafting refuses a ledger if its bytes changed. The helper normalizes through the source adapter when required, applies the evidence day's session window, and slims each of up to three transcripts to 256 KiB. Each candidate gets at most one worker, which requires the L1 confinement probe and the Claude engine prefix. A confinement refusal counts as a failure and stops the batch. The worker writes JSON in its own stage. The helper validates the answer, checks script syntax without executing it, and creates a separate directory for publication.

The drafts root sits outside the harness skill roots. Global drafts use the skill name as their directory key. Repository drafts append `--<scope>`. A scope outside the skill name grammar uses a tilde followed by its SHA-256 digest. Listings show the directory key and original scope. A lock covers publication, stage cleanup, and drops. A drop returns exit 2 if the lock is busy. Initial publication renames the staged directory. Replacing a nonempty draft uses an atomic directory exchange on macOS or Linux, which preserves the old draft if the exchange fails. Each hidden stage records its owner's PID and start time. Cleanup removes a stage only when its PID is no longer present.

## Transcript window

Each evidence transcript is cut to its day, then to 240 head lines and 200 tail lines of 2,500 characters. On two real transcripts (24 MB and 11 MB) this kept both ends under 256 KB. The middle of a longer session is still elided, so a procedure only seen there reaches the worker through the candidate steps alone.

## Consequences

`/autodream skills` reads existing draft, candidate, and procedure files. It starts no dream. Triage checks every file of a picked draft before publishing the corrected skill. Successful sharing and explicit declines remove the draft. The automated suites use a fake engine and a fake confinement executable. A real confined Claude call with the fixture transcript remains a separate verification step.
