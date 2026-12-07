# qm prune

`internal/sessionprune` (`Run`, with `Options{Days, DryRun, LegacyRoot, LegacyShims}`) holds the
logic; `cmd/prune.go` is the flag and output wrapper, which also prunes legacy shims on the real
state root. Read the package before changing what prune removes.

- A run needs a complete tmux inventory (`AuditInventory`); live sessions are never touched.
- One run removes everything it may. A pruned manifest takes its state directory
  (`<root>/<id>`) and its runtime directory with it, in the same run. Directories with no
  manifest still go by age, and so do runtime directories with no manifest.
- A master with listed workers is held back, then decided after the other manifests. It is
  pruned in the same run only when it is older than the cutoff, not live, and none of its
  listed workers is left: each was pruned in this run, or has no manifest and is not live
  (a dangling entry would otherwise pin an old master forever; a non-live master cannot be
  mid-spawn). A listed worker that is live or has a manifest, of any age, keeps its master.
- Deregistering a pruned worker from its master uses `Store.RemoveWorkerKeepingModTime`: the
  master manifest's mtime and `updated_at` stay, so its age does not restart. The ordinary
  `Store.RemoveWorker` (delete) still bumps them.
- `--dry-run` reports exactly the paths a real run would remove.
- Lock files (`<id>.json.lock`, `.lifecycle.lock`, `.delivery.lock`, `.handoff.lock`) are not
  pruned.

## Automatic prune (`session-prune`)

- The daemon job `session-prune` (`sessionprune.Job`, registered in `newDaemonConfigWithRouter`)
  calls the same `Run`, so it removes exactly what `qm prune` would. It runs under `jobs.lock`
  like the other jobs: one minute after the daemon takes its jobs, then every 24 hours. A failed
  pass, such as an incomplete or failing tmux inventory, prunes nothing and is retried after an
  hour. Each removed path is logged to the daemon log. It does not prune legacy shims.
- `HasWork()` is always false: the job never keeps an idle daemon alive.
- Settings: `<state root>/prune-settings.json`, `{"enabled": bool, "days": int}`
  (`state.ReadPruneSettings`). Automatic prune is on at 30 days by default: a missing file or
  key means enabled and 30. The job reads the file at each pass. A file that is unreadable,
  over 64 KiB, invalid JSON or sets `days` below 1 counts as the defaults for the job (it logs the
  fault), and a write refuses to replace it.
- `qm prune auto` prints the settings as JSON. `--days N` (at least 1), `--on` and `--off` write
  them and print the result; `--on` with `--off` is an error. On a file that cannot be parsed it
  errors instead of printing or writing. No socket method, no app UI.
