# How autodream works

<p align="center">
  <img src="assets/pipeline.svg" alt="Pipeline: sessions, run.sh, sandboxed Layer 1 workers, findings files, read-only Layer 2 aggregator, then report, pins, threads and dashboard" width="100%">
</p>

```text
03:15  run.sh DATE
       enumerate sessions    keep those with a record inside the local day
       L1: one cheap-model call per session       -> findings/DATE/<hash>.json
       rollup: the runner counts sessions, categories, failures
                                                  -> rollup.tsv, categories.tsv
       L2: one aggregator call, tools Glob + Read -> report on stdout
       run.sh writes dreams/DATE.md, pins to Mnemopi, threads.jsonl, the notification
```

| Part | Role |
|---|---|
| Layer 1, `prompts/SESSION_TRIAGE.md` | Reads one transcript, writes one findings JSON. Default model on the claude engine is `claude-haiku-5-5` at effort `high` (`deepseek/deepseek-flash` on omp) |
| Layer 2, `prompts/PROMPT.md` | Reads every findings file, ranks by frequency and severity. No Write tool: the runner parses its stdout |
| Adapters, `adapters/<name>/` | The only code that knows a harness. `claude`, `codex`, `agy`, and `omp` ship, and a new harness is one directory |
| State | Everything is on disk and every step is idempotent, so any date can be rebuilt |

## Features

| Feature | What it does | Details |
|---|---|---|
| Every Claude config dir | Scans each `~/.claude*/projects`; asks once whether to index each | `bin/root-probe.sh`, `SESSION_ROOTS` |
| Codex sessions | Reads `~/.codex/sessions` JSONL rollouts, filtering harness boilerplate and flagging guardian/subagent sidechains | `adapters/codex/` |
| Antigravity (`agy`) sessions | Reads `~/.gemini/antigravity-cli/brain` transcripts and resolves workspaces from `conversation_summaries.db` | `adapters/agy/` |
| OMP sessions | Reads the live branch of OMP's append-only session tree | `adapters/omp/` |
| Remote hosts | One-way rsync of another machine's transcripts before the scan | [Remote hosts](#remote-hosts) |
| Report-day window | Places a session by the timestamps inside it, not its file mtime | `bin/session-window.sh` |
| Long sessions | Opt-in chunked triage reads a long transcript in sequential chunks instead of its head and tail (past `AUTODREAM_L1_MAX_CHUNKS` the middle chunks are dropped) | `AUTODREAM_L1_CHUNK_BYTES` |
| Ranked report | Frequency times severity; eval sandboxes count at a quarter weight | `prompts/PROMPT.md` |
| Grounded proposals | A proposal that edits a file must cite the `file:line` it read | `prompts/PROMPT.md` |
| Open questions | `review.sh` walks them one at a time; a question asked three reports running is flagged | `bin/review.sh`, `bin/question-streaks.sh` |
| Memory pins | High-confidence findings become Mnemopi memories | `bin/apply-pins.sh` |
| Dropped threads | A cross-day index of work that stopped before it finished, plus ideas | [Dropped threads](#dropped-threads) |
| Upstream watch | Diffs the Claude Code, Codex, and OMP changelogs over the day | `AUTODREAM_CHANGELOG_SOURCES` |
| Notes in | Terminal notes, a synced-vault inbox, and a focus tag on a Claude Code, OMP, or Codex turn | `bin/autodream-note.sh`, `bin/autodream-focus.sh`, `mods/autodream-focus/`, `extensions/omp/` |
| Report scripts | An operator note can ask for a command's output: list the command in `$AUTODREAM_DIR/report-scripts.conf` (`<name> <path> [args...]`) and Layer 2 reads the result | `bin/report-scripts.sh` |
| X bookmarks | Idea fuel from unread bookmarks. `AUTODREAM_X_FETCH=browser` reads them through a logged-in `agent-browser` profile (log in once with `x-bookmarks.sh browser-login`) and falls back to the GraphQL path when `x-credentials` exists | `bin/x-bookmarks.sh` |
| Other extras | Finished worktree and branch pruning (opt-in, `AUTODREAM_PRUNE_ROOTS`); repos worth triaging (on by default, read-only) | `bin/prune-worktrees.sh`, `bin/triage-candidates.sh` |
| Comment ratchet | CI fails a PR that raises a file's comment count above `.comment-baseline` | `tests/comment-ratchet.sh`, `bin/comment-count.sh` |
| Self-audit | The report lists its own failures: unsynced hosts, failed workers, unconfined runs | `run-stats.txt` |

## Remote hosts

Name each host in `~/.claude/autodream/config`. An entry is `label=ssh-target:path`, entries are separated by spaces, and the path is relative to the remote home:

```bash
AUTODREAM_REMOTE_ROOTS="studio2=studio2:.claude/projects"
```

The pull is read-only on the remote and needs only `sshd` and a login that works without a prompt. A host that is down costs only its own sessions. The report names it, and a warning banner fires when every host fails.

## Dropped threads

The nightly run links sessions into `~/.claude/autodream/threads.jsonl`. An open work thread whose newest session ended unfinished shows as dropped after `AUTODREAM_THREADS_DROPPED_DAYS` (default 7) of silence. Ideas are never dropped.

```bash
~/.claude/autodream/threads.sh list
~/.claude/autodream/threads.sh move t-0123abcd done      # or open, or idea
~/.claude/autodream/threads.sh resume t-0123abcd --launch
```

## Dashboard

`autodream-web` serves five views on `127.0.0.1:47823`: Lately, Dreams, Threads, Progress, and Stats. Requests need the canonical Host and a session cookie, and `autodream-web open` signs you in. Stats shows a gap, never a zero, for anything that was not measured.

`docs/screenshots/fixture.py` writes the made-up install behind both screenshots, and `docs/demo/build.py` builds the [Pages demo](https://strml.github.io/autodream/) from it. Design notes: [`docs/design/autodream-web-2026-11-15.md`](design/autodream-web-2026-11-15.md).

## Configuration

Put settings in `~/.autodream/config` as plain `KEY=value` bash (see [`example/config.example`](../example/config.example)). Any legacy `~/.claude/autodream/config` is automatically 3-way merged into `~/.autodream/config` and removed on first run. An exported environment variable wins over the file. The full list is in [`docs/run-knobs.md`](run-knobs.md).

| Variable | Default | Effect |
|---|---|---|
| `AUTODREAM_ADAPTERS` | `claude` | Harnesses a run scans: names, or `all`. `install.sh --adapters` writes it |
| `AUTODREAM_L2_ENGINE` | first enabled adapter | Engine that runs Layer 2, and Layer 1 too unless `AUTODREAM_L1_ENGINE[_<NAME>]` says otherwise |
| `AUTODREAM_L1_MODEL_<NAME>`, `AUTODREAM_L2_MODEL_<NAME>` | the adapter manifest's model | Pin a model per engine |
| `AUTODREAM_L1_EFFORT` | `high` | Claude Layer 1 effort: `low`, `medium`, `high`, `xhigh`, `max`, or `off` |
| `FANOUT` | `8` | Layer 1 workers in parallel |
| `AUTODREAM_L1_TIMEOUT` | `1200` | Seconds before a worker and its process group are killed |
| `AUTODREAM_L1_ROUNDS` | `5` | Retry rounds for sessions with no findings |
| `AUTODREAM_L1_CONFINE` | `1` | `0` runs workers without the OS sandbox |
| `AUTODREAM_L1_CHUNK_BYTES` | `0` (off) | Split a transcript larger than this into chunks. A long session costs up to `AUTODREAM_L1_MAX_CHUNKS` (8) calls, plus a retry for each failed chunk |
| `AUTODREAM_WINDOW` | `1` | `0` places sessions by file mtime alone |
| `SESSION_ROOTS` | every indexed `~/.claude*/projects` | Colon-separated roots; `install.sh` writes the indexed set |
| `AUTODREAM_REMOTE_ROOTS` | unset (off) | Hosts to pull, as above |
| `AUTODREAM_CHANGELOG` | `1` | `0` skips the upstream changelog check |
| `AUTODREAM_VAULT_DIR` | unset (off) | A synced-vault folder: note inbox, and a copy of each report |
| `AUTODREAM_PRUNE_ROOTS` | unset (off) | Repo roots whose provably finished worktrees and branches are removed nightly |
| `AUTODREAM_TRIAGE_SURFACE` | `inline` | `cmux` opens the question walk-through in its own workspace |
| `AUTODREAM_THREADS_DROPPED_DAYS` | `7` | Days of silence before an open thread counts as dropped |
| `AUTODREAM_QUESTION_ESCALATE_AT` | `3` | Consecutive reports before a repeated question is escalated |
| `AUTODREAM_REQUIRE_LOGIN` | record only | For example `provider=firstParty auth=claude.ai`. A Layer 1 engine that does not match triages nothing, and a Layer 2 engine that does not match stops the run |
| `AUTODREAM_L1_REQUIRE_SERVED` | `0` | `1` discards a Layer 1 answer from a model other than the one requested |
| `AUTODREAM_WEB_PORT` | `47823` | Dashboard port |
| `AUTODREAM_WEB` | on | `0` makes `install.sh` skip the dashboard service (`--no-web` does the same) |
| `AUTODREAM_FORCE` | `0` | `1` rebuilds a date that already has a report |

## How it's built

Bash 3.2 for the pipeline, so it runs under macOS's stock shell. Python for the dashboard's data layer and server. TypeScript for the optional Claude Code mods in `mods/` and the OMP extension in `extensions/omp/`.

| Where | What |
|---|---|
| [`CLAUDE.md`](../CLAUDE.md) | The agent map: operating notes for working on this repo |
| [`codemaps/architecture.md`](../codemaps/architecture.md) | Data flow and file map |
| [`docs/design/`](design/), [`docs/plans/`](plans/) | Design notes and implementation plans |
| [`docs/adr/`](adr/) | Decision records for the code |
| `tests/run-all.sh` | Drives the real `run.sh` against a mock engine: no network, no model. `RUNALL_SHARD=i/n` splits it, and `tests/run-parallel.sh` runs the shards locally |
| `mods/autodream-band`, `mods/autodream-focus` | Optional Claude Code mods: a band above the prompt when a report has open questions, and a button that tags a turn for the next run. Load with `claude --plugin-dir` |
