# FAQ

## Do my transcripts leave the machine?

Yes, to the model provider of the engine you configure: Anthropic through the `claude` CLI by default, OMP's configured provider for the `omp` engine. Remote hosts are pulled to your machine over ssh and read from the local copy.

## What does it cost?

The repo has no measured nightly total, because it scales with how many sessions you ran. One data point: a real triage run on a 250 KB slice cost $0.159 with Layer 1's replaced system prompt, against $0.215 before it (2026-10-07). Chunked triage is off by default because it multiplies calls on long sessions. `run-stats.txt` records the calls made.

## Does it read Codex and Antigravity (`agy`) sessions?

Yes. Both ship as first-class adapters under `adapters/codex/` and `adapters/agy/`. Enable them with `./install.sh --adapters all` (or set `AUTODREAM_ADAPTERS=claude,codex,agy,omp` in `~/.claude/autodream/config`).

## Does it run on Linux?

The pipeline and its tests do: Linux CI runs the suite against a mock engine. Install, the launchd schedule, notifications, and the review agent are macOS. On Linux there is no nightly job, notification, or review agent. `./install.sh --no-schedule --no-review --no-web` links the scripts and prompts into `~/.claude/autodream/` (CI runs the install suites on macOS only), and you run `~/.claude/autodream/run.sh DATE` from your own scheduler.

## What if the Mac is asleep at 03:15?

`launchd` runs the job on the next wake and the later catch-up triggers (06:15, 09:15, 12:15) cover the morning. A date that already has a report makes the rest a one-second no-op. To guarantee the 03:15 trigger, run `sudo pmset repeat wake MTWRFSU 03:10:00`.

## How do I rebuild a date?

Run `~/.claude/autodream/autodream-now.sh DATE --force`. For a clean start, remove that date's `findings/` directory and its report first.

## How do I add a harness?

Add `adapters/<name>/` with `manifest.json`, `adapter.sh` (`enumerate`, `normalize`, `project`, `stats`, `slim`, `is-self`, `skills-inventory`), and `facts.md`. The contract is in [`docs/design/unify-harness-adapters-2026-08-23.md`](design/unify-harness-adapters-2026-08-23.md), and `tests/adapter-contract.sh` checks it.

## How do I leave a note for tonight's run?

Run `~/.claude/autodream/autodream-note.sh "evaluate how often /graphify fires"`, or drop a markdown file in `<vault>/inbox/` from your phone. The report answers it under Operator notes, and a note is archived only after a report reads it.
