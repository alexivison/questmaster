# Sending to a headless worker

A headless Claude, Pi or ACP worker has no terminal to type into, so `Runtime.Send` (the only
production caller is `message.nativeDeliver`) never falls back to tmux keystrokes for it. The
worker's launcher opens its native inbox a moment after its spawn or a Continue, so a send first
waits for `Runtime.InboxReady` (`waitForHeadlessInbox`, polled every 100 ms, bounded at
`InboxMessage.InboxWait`, `DefaultHeadlessInboxWait` = 5 s), under the delivery lock. Past the bound
the send fails with "headless Claude/Pi is not accepting messages" and the cause. Codex has no
readiness check and no wait: its socket refuses at once.

## A launcher that has exited

The wait is for a launcher that is still starting, so it needs a live process. Agent panes remain on
exit, so a launcher that crashed or exited leaves a pane whose tmux session, role and manifest all
still resolve: `Relay` reaches `Runtime.Send`, the inbox is never ready, and without a check the send
polls the full 5 s and then fails. `send all` is sequential, so each dead worker added 5 s.

`waitForHeadlessInbox` checks the pane's process before it starts and on every poll, and ends at once
with `agent.ErrWorkerNotRunning` ("headless worker is not running: ...; questmaster session continue <id>
restarts it"). It does not wrap `ErrInboxUnavailable`, which would let `deliverToPane` type into the
dead pane. Two signs of a dead launcher:

- **tmux reports no pid.** tmux 3.8 prints an empty `#{pane_pid}` for a pane whose process has exited
  (the pid is not kept), and `tmux.Client.PaneIdentity` returns `tmux.ErrPaneExited` for it. Any other
  identity failure leaves the liveness unknown: the wait goes on without the check and the send reports
  what is wrong. Without the sentinel, Claude's readiness check read an unreadable pane as "nothing to
  wait for" and the send failed fast with only an obscure "invalid pid".
- **A pid no process has.** An older tmux that keeps the pid of a dead pane, or a launcher that dies
  during the wait, is caught by signal 0 on the pinned pid (`processGone`); a poll spawns nothing.

A launcher that is alive and still starting keeps the bounded wait.

## One pane lookup per send

`PaneIdentity` is a `tmux display-message` spawn. `InboxMessage.PinPane` returns a message whose
`PaneIdentity` runs at most once (a failure is not kept, so a later call asks again): `Runtime.Send`
pins before the readiness check, the liveness check, every poll and the send itself, and
`Service.awaitInbox` pins for a jump's or a return's wait. The pane's pid cannot change in that time:
a relaunch that would replace it needs the handoff lock, which a send holds shared, and a switch holds
the delivery lock; a jump's launcher execs the TUI in the same process.
