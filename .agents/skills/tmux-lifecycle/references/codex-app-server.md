# Codex app-server reclaim

The rule summary is in "Codex app-server ownership" in `SKILL.md`. This file holds the detail: `internal/codexnative/app_server_record.go`, called from `Run` in `run.go`.

A launcher killed without running its defers (a SIGKILL, or a crash) leaves its Codex app-server holding the session socket. The next launcher stops at `clearStaleSocket` with "Codex app-server socket already exists; refusing a second owner", so Continue cannot start a new app-server.

## The record

Once the socket answers, `recordAppServer` writes `codex-app-server.json` in the runtime directory. It holds the app-server's PID and an identity: a SHA-256 of the `ps -o lstart=,command= -p <pid>` output (start time and command line). A launcher killed before the socket answers writes no record, so the refusal above still applies there. The write is best effort: if it fails, the launch goes on.

## Reclaim

`Run` calls `reclaimAppServer` after it takes the runtime lock and before `clearStaleSocket`:

- No record: nothing happens.
- A record that cannot be read, is malformed, or names PID 1 or less: the file is removed. Nothing is signalled.
- A PID that is not running, or whose identity no longer matches (the PID was reused): the record is removed. Nothing is signalled.
- A matching identity: `stopExactPID` sends SIGTERM to that PID, waits 2 s, then sends SIGKILL and waits 2 s more. If the process still runs, `Run` returns an error and the record stays, so the next launcher tries again.
- An identity that `ps` cannot read: the record is kept and nothing is signalled. `clearStaleSocket` still refuses while the socket answers, as before.

Only the recorded PID is signalled, never its process group. Children the orphaned app-server started are not signalled.

## Clean stop

A clean stop removes the record after the app-server has stopped. `removeAppServerRecord` removes the file only while it still names that launcher's PID, so a launcher that outlived its replacement does not erase the replacement's record.

## Limits

- The identity check and the signal are two steps. A PID can be reused between them. The window is milliseconds, and a reused PID would also need the same start time and command line.
- `ps` is the only external command added. When it fails, nothing is signalled.
