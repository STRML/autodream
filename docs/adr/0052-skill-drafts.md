# Nightly skill drafts and on-demand builds

Status: accepted · Date: 2026-11-30 · Code: `bin/run.sh`, `bin/skill-drafts.sh`, `bin/skill-drafts.py`, `prompts/SKILL_DRAFT.md`

## Context

The procedure rollup proposes recurring work for a skill. Preparing a draft during the night gives Sam a concrete artifact to read when deciding which skills to publish.

## Decision

L2 emits candidates as a structured trailer. After delivering a complete report, the runner writes the candidate file with one rename. A rebuild retires the previous candidate file before it runs. A missing procedure measurement leaves the candidate file available for inspection and suppresses draft workers.

The helper resolves date and hash pairs through each day's runner-owned `sessions.txt`. Before L1 runs, the runner snapshots the ledger digests for the 14-day evidence window in memory. Drafting refuses a ledger if its bytes changed in the meantime. Each candidate gets at most three transcript slims and one worker. The helper requires the L1 confinement probe and the Claude engine prefix before it launches the worker. The worker writes JSON in its own stage. The helper validates the answer, checks script syntax without executing it, and creates a separate directory for publication.

The drafts root sits outside the harness skill roots. A lock serializes writes, stage cleanup, and drops. Initial publication renames the staged directory. Replacing a nonempty draft uses an atomic directory exchange on macOS or Linux. If exchange fails, the old draft stays in place. Hidden staging directories are omitted from listings and cleared on the next build.

## Consequences

`/autodream skills` reads existing draft, candidate, and procedure files. It starts no dream. Triage checks every file of a picked draft before publishing the corrected skill. Successful sharing and explicit declines remove the draft. The automated suites use a fake engine and a fake confinement executable. A real confined Claude call with the fixture transcript remains a separate verification step.
