# Triage reservations in bare repos and after failed adds

PR: https://github.com/STRML/autodream/pull/287. Gate rounds 1-4 ended PASS at a662ee4; the tight debate panel then asked for the changes below, which moved the head, so this plan grants rounds 5-7.

## Findings, grouped by the mistake behind them

| Group | Findings | Mistake | Design change |
|---|---|---|---|
| A. Leftover state from a failed add | r1 P0: `branch -D` after a failed add could delete another process's branch; panel: a failed add left the branch, so retries failed | `worktree add -b` creates the branch before it can fail | Add the worktree `--detach`, then `checkout -b` inside it; if that fails, remove only the worktree just made. No branch is ever deleted, and a failed add creates none |
| B. Misreported blockers | panel: a merged branch still checked out in a worktree got "no worktree, delete it", which git refuses | one message covered two states | Check `worktree list --porcelain` first and name the worktree holding the branch |
| C. Repo ownership in the prompt | r1 P1: every file under `~/.claude` sent to dotfiles; r2 P1: a symlink's target confused with the link | ownership stated by directory, not by file | Step 5 resolves per file: an edit through a symlink goes to the target's checkout, a change to the link to the repo tracking it, a file `ls-files --error-unmatch` confirms to `~/.dotfiles` |
| D. Lookup command robustness | panel: relative path resolved from the caller's cwd; unquoted `$HOME` splits on a space | command written for one cwd and one `$HOME` | `git -C "$HOME" --git-dir="$HOME/.dotfiles" --work-tree="$HOME"` with a path relative to `$HOME` |
| E. Lost diagnostics | panel: hook output on stdout discarded | `2>&1 >/dev/null` | capture both streams |

Not taken: moving bare-repo worktrees out of `$GIT_DIR` (`~/.dotfiles/.claude/worktrees` is the convention already in use) and moving resolution from the prompt into code (a resolver is a larger change than this PR's goal of documenting the bare repo).

## Failure matrix (bin/triage-inflight.sh reservation)

| State | Exit | Message | Left behind |
|---|---|---|---|
| target dir exists and is non-empty | 2 | git's add error | nothing (no branch, no reservation) |
| re-run after that | 2 | same error | nothing |
| branch exists, not in a worktree | 2 | names the leftover branch | branch untouched |
| branch checked out in another worktree, its PR merged | 2 | names that worktree | worktree and branch untouched |
| `checkout -b` fails after a detached add | 2 | git's checkout error | detached worktree removed, reservation removed |
| `checkout -b` fails and `worktree remove` fails too | 2 | both errors, and the path to remove by hand | detached worktree, which a re-run names as `registered` until removed |
| killed between the detached add and `checkout -b` | none | none | detached worktree and reservation; the reservation's base and the detached path show it on the next run |
| repo path carries a keyword (`dotfiles`) | per the other rows | worktrees match on the path below `.claude/worktrees/` and the branch only | nothing |

## Round 5 prep (fable-review on this plan)

Folded in: remove failure reported with the path; a test for the failed branch step (stub `GIT_FAIL_ON='checkout -q -b'`); a bare-repo fixture; one `worktree list` read reused; step-5 phrases guarded in `tests/review-prompt.sh`; ADR 0022 records the decision; `REPO` made absolute; the re-run test no longer accepts the removed message.
| clean | 0 | `reserved` | worktree on the new branch |

## Tests

`tests/triage-inflight.sh`: refused add exits 2 with git's error and leaves no branch; re-run exits 2 and says why; leftover branch named; merged branch held by a worktree named. 57 pass. `review-prompt` 116, comment ratchet 80, lint clean.

## Round 5 fixes

| Finding | Fix |
|---|---|
| P0 forced removal could delete files a hook made; P1 a hook failing after add or checkout left a worktree or branch | the reservation runs git with `-c core.hooksPath=/dev/null`, so no repo hook runs in a reservation; the cleanup is a plain `worktree remove`, which refuses a dirty tree |
| a detached worktree from a killed run lost its keywords | a worktree's reservation key is its branch, or for a detached one its name below `.claude/worktrees/`, which is the branch the run was making |
| a worktree outside `.claude/worktrees` matched on its parent path | it matches on its own directory name only |
| `ls-files --error-unmatch` matched pathspec globs | the step-5 command adds `--literal-pathspecs` |
| a failed reservation removal went unreported | the exit-2 message names the reservation file |
| the no-reservation test read the caller's directory | it checks the absolute reservation path |

Tests added: a failing `post-checkout` hook neither runs nor blocks; a detached leftover sharing a keyword is in flight (exit 1), one without is listed (exit 3); a keyword in an outside worktree's parent directory is not in flight.
