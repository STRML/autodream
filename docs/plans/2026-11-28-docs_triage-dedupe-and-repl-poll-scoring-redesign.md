# Redesign: triage in-flight check and the poll-loop exemption

Branch: docs/triage-dedupe-and-repl-poll-scoring. Rounds 1 to 4 of codex-review blocked with 7, 5, 3 and 2 findings (`.git/review-gate/docs_triage-dedupe-and-repl-poll-scoring/round-{1,2,3,4}.md`). A `fable-review` pass on the first version of this plan returned REVISE with two blockers and two high findings. This version folds them in.

## What blocked, grouped by the mistake behind it

| Group | Findings (round) | The mistake | Step that would have caught it in round 1 |
|---|---|---|---|
| A. Proxies for "active" | skipped decisions suppress approved work (1); work started before today ignored (1); completed branches suppress later work (2); fresh branch not counted (3); merged branch without a PR counts (4) | Prose in three hand-mirrored prompts judged "in flight" from age, name, PR state or logged decisions. Every proxy had a counter-case, and every fix moved the hole. | Put the judgment in one tested script and run it against a table of repo states before writing any prompt sentence |
| B. Check before the action is final | modified decision not checked (1); failed search read as empty (1) | The check was bolted on before step 6 without listing the paths into step 6 or the outcomes of each probe. | List the paths into the action and the outcomes of each probe (found, none, error) |
| C. No reservation | two sessions both pass the check (1, 2, 3) | Read-then-act with no claim. Sessions share no key for an item, so a per-item claim is impossible. | Name the race first; pick a keyless claim |
| D. A partial time budget | budget excludes command time (1); unknown command duration treated as zero (2, 3, 4) | A premise taken on trust. The reviewer assumed inner call time counts against the 600 s cap. It does not. | Read what the cap counts before modelling it |
| E. A second site that cannot count | L2 recount unreliable; dropping a finding drops a session (1, 2) | A backstop in PROMPT.md for a rule L1 owns. L2 sees one-line summaries. | Check what L2 can see before adding a rule there (removed in round 2; PROMPT.md is at main) |

## Design

### In-flight check: one script, three thin prompt copies

`bin/triage-inflight.sh REPO BRANCH KEYWORD...` replaces the prose in `bin/review.sh`, `mods/autodream-band/hooks/lib.ts` and `skills/autodream/SKILL.md`. The copies say when to call it and what each exit code means; the judging exists once.

```
flock <git-common-dir>/triage-claim.lock      (kernel releases it on death: no stale claim)
git fetch origin; gh pr list --state all
judge every open PR, worktree and branch that names the item
in flight?   print rows, exit 1, create nothing
none?        git worktree add -b BRANCH, print "reserved", exit 0
anything unreadable (no gh, no network, no repo, bad branch, no keyword in the branch name)   exit 2
```

| Artifact | In flight when |
|---|---|
| Open PR | its branch or title names the item (or the branch holds a reservation sharing a keyword) |
| Worktree (not the first, main, entry of `git worktree list`) | its path or branch names the item, or its reservation shares a keyword, unless a merged or closed same-repo PR has the branch's current tip as its head. A fresh worktree with no commits counts |
| Branch, judged per ref (`refs/heads` and `refs/remotes/origin`, each by its own tip) | it names the item and has no merged or closed same-repo PR at that tip, no open PR counts it as finished, and it is not an ancestor of the default branch |
| A merged or closed PR at the tip, an ancestor branch with no PR | never (a squash-merged branch is finished because its PR says so, not because git says so; an old PR at another tip says nothing about a reused name) |
| Skipped, discussed or logged decisions | not read at all |

The fix branch must carry a keyword, so the next session's check sees the reservation. Group A goes away because no row uses age, a log or a name pattern beyond the keyword. Group C goes away because check and reservation happen under one kernel lock. Group B: the prompt calls the script for any decision about to execute, approved or modified-and-confirmed, against the final target, and exit 2 means ask. A decision that changes no repo skips the step.

### Poll-loop exemption (prompts/SESSION_TRIAGE.md, tool_loop row only)

The REPL cap counts the script's own time, inner tool calls excluded. Evidence from this session: its first over-long script was stopped with "REPL execution timed out after 30000ms of script time (inner tool calls excluded)", and the REPL tool's own documentation says the limit excludes "the tool calls it awaits". So iterations x sleep is the whole budget, which is the rule Sam set. The row keeps that rule and says why the inner calls add nothing. The two evidence cases (25 x 20 s = 500 s and 30 x 20 s = 600 s) stay unscored. Group D was a wrong premise, not a design gap, so no clause for unknown call time is needed.

PROMPT.md stays at main (group E).

## Failure matrix

| # | State | Expected | Test |
|---|---|---|---|
| 1 | Open PR names the item | exit 1, URL printed, nothing created | tests/triage-inflight.sh |
| 2 | Registered worktree names the item, no commits, no PR | exit 1 | same |
| 3 | Local branch with unmerged commits, no PR | exit 1 | same |
| 4 | Remote-only branch with unmerged commits, no PR | exit 1 | same |
| 5 | Keywords are OR, case-insensitive | exit 1 | same |
| 6 | Branch already merged (ancestor), no PR | exit 0, worktree reserved | same |
| 7 | Squash-merged branch (commits off main, PR MERGED) | exit 0 | same |
| 8 | Branch whose only PR is CLOSED | exit 0 | same |
| 9 | Leftover worktree on a branch with a MERGED PR | exit 0 | same |
| 10 | Open PR and branch that name another item | exit 0 | same |
| 11 | gh fails | exit 2, nothing created | same |
| 12 | Not a repo, bad branch name, no keywords, branch name without a keyword | exit 2 | same |
| 13 | Two sessions start together | one exit 0, one exit 1 | same |
| 13a | Second session words the item with other keywords but shares one | exit 1 (reservation keywords are recorded and matched) | same |
| 13b | Check launched from inside a reserved linked worktree | exit 1 (main checkout is the first porcelain entry, not the caller's) | same |
| 13c | Reused branch name, old PR closed at another tip | fresh worktree still in flight | same |
| 13d | Local branch an ancestor of main, remote branch of the same name has newer commits | exit 1 (each ref judged by its own tip) | same |
| 13e | Branch deleted on origin | not in flight (fetch --prune) | same |
| 13g | Second session shares no keyword with an active reservation | exit 3 prints it; the session judges; `--proceed` reserves | same |
| 13h | Old closed PR whose head is the default tip, fresh reservation of the same name | still in flight (PRs at the reservation's recorded base never finish it) | same |
| 13i | Branch names differing only by _ and / | separate reservation files | same |
| 13j | Reservation file unreadable | exit 2 | same |
| 13f | git worktree list or for-each-ref fails; a PR list fills its limit; no origin | exit 2 | same |
| 14 | Prompt copies keep the call, the exit-code meanings and the no-repo skip | all three copies and the launched prompt contain them, before the executing step | tests/review-prompt.sh, mods/autodream-band/tests/lib.test.ts |
| 15 | Poll loop 30 x 20 s with a break | no tool_loop (row names the rule and why) | tests/run-all.sh |
| 16 | Poll loop over 600 s of sleep, or no break | tool_loop | same row |

## Falsification

Mutations of the script, each run against tests/triage-inflight.sh and each turned at least one row red: no lock, no prune, PR tip comparison off, ancestor rule off, PR-list limit check off, worktree-list and for-each-ref failures read as empty, gh failure read as an empty list, stored-keyword matching off. Round 5's eight findings (different keywords, caller's worktree as main, reused branch name, truncated PR list, unchecked listings, local branch masking remote, no origin, stale remote ref) each have a row above.
