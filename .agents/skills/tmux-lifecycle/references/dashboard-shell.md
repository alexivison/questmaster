# The Battle Report's tmux session

The Battle Report has a terminal of its own, backed by one tmux session per tmux server,
`battle-report-<server label>` (`tmux.DashboardShellName`). It runs a login shell; the app
adds windows to it for pull request diffs.

## No manifest

It has no manifest, so the tracker, `qm session ls`, the Worker Log, every daemon job and
prune cannot see it. Its name does not start with `qm-` on purpose: a manifest-less `qm-`
session is an audit orphan and blocks the audit gate, while other names are skipped. The
label is part of the name because one name on two servers of a state root is a duplicate,
which fails `tmux.routes` for every session.

Its environment carries no `QUESTMASTER_SESSION` or `QUESTMASTER_RUNTIME_DIR`, so `qm` and
the agent hooks treat it as a plain terminal. Nothing is written under the state root for
its name.

**Nothing else may create a manifest-less session.**

## Creation

The serve mutation `dashboard.terminal {cwd}` re-execs the hidden `qm tmux dashboard-shell
--cwd <dir>` (`session.Service.EnsureDashboardShell`), which returns the session when it is
there and otherwise creates it in `cwd`. The reply is the session's route (the `TmuxRoute`
wire shape, plus `created`), because `tmux.routes` cannot route a session without a
manifest. Two callers may race: the loser of `new-session` takes the winner's session. A
session that cannot be set up is killed.

`exit` in its last window ends it; the next call makes a new one.

## What ignores it

- `SessionClosed` returns at once for the name (`tmux.IsDashboardShell`).
- Settings → tmux does not count it (`tmuxconfig.Status`).
- "Restart" is not blocked by it and ends it with the server.

## Restart

`tmuxconfig.RestartIfEmpty` is one `if-shell`, so a session started meanwhile is never
killed. tmux counts inside it: `#{server_sessions}`, then an `x` when this session is one
of them (`2x` is this session and one other). Only `0` or `1x` kills; anything else prints
the count and refuses. The kill needs that positive proof because tmux bounds the time and
depth of a format expansion: a condition that killed on an empty result would kill live
sessions when an expansion failed or was cut short.
