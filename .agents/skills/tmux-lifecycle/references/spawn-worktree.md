# worker spawn --worktree

`questmaster worker spawn "Title" --worktree <branch> [--base <ref>] [--no-setup]` creates a git worktree, prepares it and starts the worker in its root. `internal/worktree` does the git work; `cmd/spawn.go` passes it to `session.Start` as `PrepareCwd`. It is a CLI flag only, not on the serve socket. The reply adds `worktree` (path) and `branch`.

## Order

1. `Start` checks the title, master, agent, model and effort, then `checkBeforePrepare` repeats early what launch checks under its locks: handoff gate, title clash, harness install, socket path, tmux server owner.
2. `PrepareCwd` runs outside every lifecycle lock, because a setup script may take minutes. Launch then checks everything again under the locks, so a clash that appeared meanwhile fails there and is rolled back.
3. A failure before the agent's pane is respawned calls `Worktree.Remove`. After that (`launchConfig.started`) the worktree stays and the error says so. An interrupted `respawn-pane` counts as started.

`--worktree` takes SIGINT, SIGTERM and SIGHUP as a cancelled context so the undo runs. SIGKILL leaves the worktree behind.

## Git

- The main checkout comes from `git worktree list`, so a linked worktree or subdirectory works. A bare repository has none and is refused.
- The remote is `origin`, or the only one. `ls-remote --symref` names its default branch, since the local `origin/HEAD` can be stale. That and the fetch share a 2 minute limit. A fetch that lost a ref lock to another spawn is run once more.
- New branch: the fetched default branch, or `--base` (resolved in the calling checkout), always `--no-track`. Local branch: checked out as it is. Remote-only branch: `--track`. `--base` with either is refused.
- Path: `<main checkout>-worktrees/<branch, slashes as dashes>`. `os.Mkdir` claims it, so the undo never touches a directory another process made.
- Children run in their own session: no terminal prompt, and a stop reaches everything they started.

## Files from the default branch

`.worktreeinclude` and `.questmaster/worktree-setup` are read from the fetched default commit, never from the branch being checked out. For the same reason a relative `core.hooksPath` is pinned to the main checkout; git would resolve it inside the new worktree and run that branch's `post-checkout`.

`.worktreeinclude` has gitignore syntax and the meaning Claude Code documents. A file is copied when it

- matches a pattern,
- is ignored by git in the main checkout, and
- is ignored in the new worktree too. One that is not is skipped and named on stderr, and the spawn goes on. Otherwise an older branch without the rule would receive a `.env` that its worker's `git add -A` commits.

There are no default patterns. A pattern that can match at any depth (`**/x`, or plain `x`) reaches into a directory that is ignored as a whole only when its first name is in that directory's path: `**/config.json` takes nothing from `node_modules`; `vendor/**/config.json` does from `vendor`. git does all matching, in an empty scratch repository. A symbolic link is copied as a link, and both ends go through `os.Root`. Files are APFS clones where the volume allows it.

The setup script must be executable (mode 100755) and start with a `#!` line. It runs from a private copy, so `$0` is outside the repository; the working directory is the new worktree and `QUESTMASTER_MAIN_CHECKOUT` is the main checkout. It has 5 minutes, and its output goes to stderr.

## Removal

Nothing removes a worktree later: delete, prune and close leave it alone.
