<p align="left">
  <img src="docs/assets/logo.png" alt="autodream" width="420">
</p>

<p align="left">
  <a href="https://github.com/STRML/autodream/actions/workflows/tests.yml"><img src="https://img.shields.io/github/actions/workflow/status/STRML/autodream/tests.yml?branch=main&label=tests" alt="tests"></a>
  <a href="https://github.com/STRML/autodream/actions/workflows/launchd.yml"><img src="https://img.shields.io/github/actions/workflow/status/STRML/autodream/launchd.yml?branch=main&label=launchd" alt="launchd"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/STRML/autodream" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20(core)-lightgrey" alt="platform: macOS, Linux for the core pipeline">
  <a href="https://strml.github.io/autodream/"><img src="https://img.shields.io/badge/demo-dashboard-blue" alt="dashboard demo"></a>
</p>

**Your coding agents work all day. `autodream` reviews their sessions while you sleep.**

Every night at 03:15, `autodream` reads yesterday's Claude Code, Codex, Antigravity (`agy`), and OMP transcripts and leaves you one ranked morning report: what kept going wrong, which threads you dropped halfway, what changed in upstream CLIs, and which lessons are worth pinning to memory.

![Lately dashboard: each night as one compact table per repo, with sessions, time, outcome counts, and newest goals](docs/screenshots/lately.png)

*The local dashboard's front page on synthetic data. [Click through the live demo](https://strml.github.io/autodream/) to inspect all five views (Lately, Dreams, Threads, Progress, and Stats).*

## Why run it every night

| | |
|---|---|
| Catch recurring agent loops | Ranks repeated failures by frequency times severity so you fix the real bottleneck once instead of fighting the same mistake all week. |
| Grounded fixes, not vague advice | Every proposed rule or doc edit cites the exact `file:line` it inspected, and `review.sh` walks open questions one by one in the morning. |
| Never drop a half-finished thread | Tracks open work across days in `threads.jsonl`, flags threads that go quiet, and lets you resume them with one command. |
| Remember what worked | Promotes high-confidence lessons into Mnemopi memories automatically, and tracks upstream Claude Code, Codex, and OMP changelog updates overnight. |
| Turn repeated work into shared skills | Clusters reusable procedures across sessions and proposes build-ready skills shared by Claude Code, Codex, and OMP. |
| Multi-machine and multi-harness | Scans Claude Code (`~/.claude*/projects`), Codex (`~/.codex/sessions`), Antigravity (`~/.gemini/antigravity-cli/brain`), and OMP session trees, plus remote hosts over read-only ssh. |
| Sandboxed by default | Layer 1 workers run inside macOS `sandbox-exec` or Linux `bwrap` confinement, and Layer 2 holds `Glob` and `Read` only. |

## What you wake up to

Each morning brings a dated Markdown report in `~/.claude/dreams/`, a short list of open questions to approve or dismiss, and an updated local dashboard on `127.0.0.1:47823`:

```markdown
## Activity snapshot
- 21 sessions (18 top-level, 3 nested workers under 2 parents) across 6 projects
- Outcomes: 12 fully, 3 mostly, 1 partial, 2 unclear

## Top patterns (ranked)
### Editing files before reading them
- **Category**: tool_loop  |  **Count**: 6  |  **Severity**: high
- **Proposed action**: pin "Read a file in-session before the first Edit"
- **Grounded against**: CLAUDE.md:42  |  **Confidence**: high

## Open questions for the user
1. **Read-before-Edit reminder** - add one to the project CLAUDE.md?
```

See a full sample report in [`example/2026-05-25.md`](example/2026-05-25.md). The dashboard also tracks nightly session volume, tool calls, and progress over time:

![Stats dashboard: nightly user messages and tool calls as line charts with per-night values](docs/screenshots/stats.png)

## Get started

Requires macOS (or Linux for the core pipeline) and at least one supported agent CLI (`claude`, `codex`, `agy`, or `omp`).

```bash
git clone https://github.com/STRML/autodream ~/git/autodream
cd ~/git/autodream
./install.sh --dry-run                               # preview every change first
./install.sh                                         # install nightly launchd job, review agent, and dashboard
./install.sh --adapters all                          # optional: scan Claude Code, Codex, agy, and OMP
```

Run your first night right away instead of waiting for 03:15:

```bash
~/.claude/autodream/autodream-now.sh --watch         # build yesterday's report now
~/.claude/autodream/autodream-web open               # open the local dashboard
~/.claude/autodream/review.sh                        # walk open questions one at a time
```

In any Claude Code session, `/autodream` shows what is waiting, starts yesterday's run, and walks unanswered questions.

## Pair it with hubbahubba

Pair `autodream` with [hubbahubba](https://github.com/STRML/hubbahubba) to turn your nightly findings into trending GitHub repository recommendations matched to the exact problems you hit yesterday - screened through a local privacy firewall and presented in a sliding terminal card browser.

## Go deeper

- [docs/how-it-works.md](docs/how-it-works.md) - two-layer pipeline diagram, full feature inventory, remote hosts, dropped threads, and key settings
- [docs/safety.md](docs/safety.md) - Layer 1 OS sandboxing (`sandbox-exec` / `bwrap`), Layer 2 read-only boundaries, and self-pollution guards
- [docs/run-knobs.md](docs/run-knobs.md) - complete environment and config variable reference (`example/config.example`)
- [docs/faq.md](docs/faq.md) - costs, privacy, Linux setup, waking a sleeping Mac, rebuilding a date, and adding a harness
- [CLAUDE.md](CLAUDE.md) & [docs/adr/](docs/adr/) - architecture map and decision records
- [LICENSE](LICENSE) - MIT
