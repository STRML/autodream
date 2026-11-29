# Safety and sandboxing

Transcripts hold whatever your sessions held, including text from web pages and tool output. The pipeline assumes a transcript can contain instructions aimed at the model reading it, and limits what that model can do.

```text
L1 engine call
  runs under    sandbox-exec (macOS) or bwrap (Linux)
  can write     its own staging dir under $AUTODREAM_DIR/staging/, plus the engine's short write list (claude: its CLI cache; omp: none)
  cannot write  findings/, dreams/, $AUTODREAM_DIR, config, settings, hooks, skills, plugins
  runner        copies the answer out after the engine exits, only if it is a regular file
```

| Boundary | What holds | When it cannot |
|---|---|---|
| Layer 1 writes | The sandbox above. Reads, network, and exec are unchanged, because a worker must read the transcript and reach its provider | No working sandbox: workers run unconfined, `run-stats.txt` says `l1_confined: no`, and the log warns. An engine whose adapter declares no write list (`l1-writes`) is reported as `l1_confined_<engine>: no`. The claude and omp adapters both declare one, so both engines are confined |
| omp Layer 1 state | Each confined omp worker runs with a throwaway `HOME` inside its stage. The databases are copied there with the OAuth credential rows left out, so a worker cannot rotate your refresh token. omp's memory backend is off for these calls | A model whose only credential is OAuth leaves omp unconfined (`l1_confined_omp: no`, with the reason) |
| Layer 1 probe | Each run checks that a write beside the staging dir is refused | A tool that accepts a profile and confines nothing counts as no sandbox |
| Layer 2 | `Glob` and `Read` only, on both engines. The runner takes the report from stdout only when the end sentinel is present, and pins only from a closed block after it | A capture with no sentinel is kept as a partial and retried |
| Pins | `apply-pins.sh` refuses a pin for a project with no sessions that night, and keeps a ledger so a rerun skips a stored pin | A failed call writes no ledger row, so a rerun retries it. A pin stored but not recorded (`unledgered`) is stored again by a rerun |
| Counts | Session, category, and failure tallies come from `rollup.tsv`, built from the runner's own session rows | A model's number never replaces one of these |
| Self-pollution | Workers run with `--no-session-persistence`, from a working directory that is wiped before and after, and enumeration drops any transcript whose first turn is one of autodream's own prompts. Without these, 215 sessions were enumerated on 2026-05-29 against 21 real ones | Older stubs in the real bucket are removed by `bin/prune-self-sessions.sh --delete` |
| Dead network or refusing provider | The date is left unassembled and a later trigger retries it, so no report is built from a short corpus | A remote host that fails to sync does not defer the date: the report names the host and a finished report is not rebuilt |

The sandbox bounds what a worker can write. Layer 2's grounding and triviality gates check what a bad transcript can make a worker say, so read open questions before you approve anything. Layer 1 workers run with `bypassPermissions`: do not run autodream in a shared environment.
