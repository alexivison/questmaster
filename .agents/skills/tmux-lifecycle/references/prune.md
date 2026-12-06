# qm prune

`cmd/prune.go`. Read it before changing what prune removes.

- A run needs a complete tmux inventory (`AuditInventory`); live sessions are never touched.
- One run removes everything it may. A pruned manifest takes its state directory
  (`<root>/<id>`) and its runtime directory with it, in the same run. Directories with no
  manifest still go by age, and so do runtime directories with no manifest.
- A master with listed workers is held back, then decided after the other manifests. It is
  pruned in the same run only when it is older than the cutoff, not live, and every worker
  it lists was pruned in this run. A listed worker that stays (recent, live, or with no
  manifest) keeps its master.
- Deregistering a pruned worker from its master uses `Store.RemoveWorkerKeepingModTime`: the
  master manifest's mtime and `updated_at` stay, so its age does not restart. The ordinary
  `Store.RemoveWorker` (delete) still bumps them.
- `--dry-run` reports exactly the paths a real run would remove.
- Lock files (`<id>.json.lock`, `.lifecycle.lock`, `.delivery.lock`, `.handoff.lock`) are not
  pruned.
