# qm session prune

`internal/sessionprune` (`Run`, with `Options{Days, DryRun, LegacyRoot, LegacyShims}`) holds the
logic; `cmd/prune.go` is the flag and output wrapper, which also prunes legacy shims on the real
state root. Read the package before changing what prune removes.

- A run needs a complete tmux inventory (`AuditInventory`); live sessions are never touched.
- A session's age is its newest sign of life (`lastActivity`): the latest mtime of its manifest,
  `<root>/<id>/state.json` and `<root>/<id>/state.jsonl`, a missing file counting for nothing. A
  session that stopped with no close handler (a reboot, a tmux server crash) keeps the manifest's
  mtime from its last write, but its hooks wrote state until the end, so it is not pruned for
  being "old" before the cutoff has passed since that. One rule serves plain sessions, master
  candidates and `--dry-run`.
- One run removes everything it may. A pruned manifest takes its state directory
  (`<root>/<id>`) and its runtime directory with it, in the same run. State directories with no
  manifest still go by age, and so do runtime directories under `<root>/runtime` with no
  manifest (a session being created can have one before its manifest).
- The legacy root (`/tmp`, `Options.LegacyRoot`) is never scanned: every `qm-*` name passes
  `IsValidSessionID`, including the daemon's socket directory `/tmp/qm-<uid>` and other tools'
  scratch directories. Only `<legacy root>/<id>` of a manifest pruned in the run that records
  no `runtime_dir` is removed, and only by a manual `qm session prune`.
- A master with listed workers is held back, then decided after the other manifests. It is
  pruned in the same run only when it is older than the cutoff, not live, and none of its
  listed workers is left: each was pruned in this run, or has no manifest and is not live
  (a dangling entry would otherwise pin an old master forever; a non-live master cannot be
  mid-spawn). A listed worker that is live or has a manifest, of any age, keeps its master.
- Deregistering a pruned worker from its master uses `Store.RemoveWorkerKeepingModTime`: the
  master manifest's mtime and `updated_at` stay, and it does not touch `state.json`, so the
  master's age does not restart. The ordinary
  `Store.RemoveWorker` (delete) still bumps them.
- `--dry-run` reports exactly the paths a real run would remove.
- Lock files: see below.

## Lock files

A session leaves up to four lock files in the state root: `<id>.json.lock` (manifest),
`.lifecycle.lock`, `.handoff.lock` and `.delivery.lock` (`Store.SessionLockPaths`). flock locks
the open file, not the path, so removing a file a caller is blocked on would let that caller and
a newcomer who creates a fresh file both hold "the same" lock.

- Every one of the four goes through `lockFileMode` (the manifest lock too, `Store.withLock`).
  After `flock` is granted it compares the open file with the file now at the path; if the path
  is gone or is another inode it closes and starts again. Only `removeLockFile` deletes a lock
  file: it holds the lock, asks `removable` under it, and unlinks. It never creates the file.
- `Store.RemoveSessionLocks` removes a session's locks only while the session has no manifest
  (checked under each lock). The caller guarantees the session is not live in tmux and holds
  none of its locks. `notAfter` keeps a lock modified after it (zero: no limit). A lock held past
  2 s stays. An older `qm`, such as the one in an installed
  app, lacks the retry above: that is why only a session nothing should still be locking is
  touched.
- `qm session prune` removes the locks of each manifest it prunes, and the locks of any session with no
  manifest that tmux does not list. The second kind goes only when the lock file's own mtime is
  older than the cutoff, like an orphan directory: a session being created can hold a lock before
  its manifest exists, and an older `qm` has no retry, so age is the margin. A manifest pruned in
  this run takes its locks at once. A run reports only
  lock files that existed when it started (removing a worker briefly creates its master's lock),
  so `--dry-run` lists the same paths. Each removed lock counts in `pruned` like a directory.
  Other `*.lock` files (`theme.lock`, the PR registry) are not session locks and stay.
- `qm session delete` removes the locks of the sessions it deleted (a master and its workers) after it
  releases the lifecycle locks it held, and of an unknown ID, so deleting one leaves none. Deleting
  a running session kills it, and the `session-closed` hook then waits on its lifecycle lock; when
  it finds no manifest it removes the session's lock files again (outside the lock), since its wait
  recreated the ones delete had unlinked.
- A close removes the runtime directory only when no launcher holds its lock
  (`launcher.RemoveDirIfFree`). A launcher still stopping its harness keeps the directory, so a
  Continue reuses it and its new launcher waits on the real lock; delete and prune remove the
  directory with the manifest, so a closed session that is never continued is still cleaned up.

## Automatic prune (`session-prune`)

- The daemon job `session-prune` (`sessionprune.Job`, registered in `newDaemonConfigWithRouter`)
  calls the same `Run`, so it removes what `qm session prune` would, less the legacy paths below. It runs under `jobs.lock`
  like the other jobs: one minute after the daemon takes its jobs, then every 24 hours. A failed
  pass, such as an incomplete or failing tmux inventory, prunes nothing and is retried after an
  hour. Each removed path is logged to the daemon log. It does not prune legacy shims and never
  touches `/tmp` (no legacy root).
- `HasWork()` is always false: the job never keeps an idle daemon alive.
- Settings: `<state root>/prune-settings.json`, `{"enabled": bool, "days": int}`
  (`state.ReadPruneSettings`). Automatic prune is on at 30 days by default: a missing file or
  key means enabled and 30. The job reads the file at each pass. A file that is unreadable,
  over 64 KiB, invalid JSON or sets `days` below 1 counts as the defaults for the job (it logs the
  fault), and a write refuses to replace it.
- `qm session prune auto` prints the settings as JSON. `--days N` (at least 1), `--on` and `--off` write
  them and print the result; `--on` with `--off` is an error. On a file that cannot be parsed it
  errors instead of printing or writing. No socket method, no app UI.
