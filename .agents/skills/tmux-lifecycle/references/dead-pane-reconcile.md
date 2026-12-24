# The `dead-pane-reconcile` daemon job

Agent panes are `remain-on-exit`: when the agent process dies, the tmux session stays and the pane
is dead. A row's state comes only from hooks and launchers, so a process that dies with none
(SIGKILL, an OOM kill, a crash, a headless launcher that is itself killed, a Codex TUI the user quit:
Codex has no exit hook) leaves the row `working`, `blocked` or `idle` for a pane that never moves
again. `session.DeadPaneJob` (`internal/session/dead_pane_job.go`, registered in
`newDaemonConfigWithRouter`) marks such a row `stopped`. It covers every harness and both roles.

## What a pass does

Under `jobs.lock`, every 10 s (`deadPanePass`):

1. Lists the manifests that are managed agents (`AgentSessionType` is master or worker) and asks the
   router's inventory which are live on the server their manifest records. No live agent session:
   `HasWork()` is false and no pane is listed. An unreadable inventory entry counts as not live.
2. One `tmux.Client.ListAgentPanes` (`list-panes -a -F`: session, pane ID, dead flag, exit status,
   signal, `#{pane_dead_time}`, role) per server that has a live agent session. A server that fails
   to answer changes nothing for its sessions. `Run` logs the pass error (when its text changes, else
   at most once a minute) and keeps ticking, returning only when its context ends: a return would
   put the job on the daemon's backoff, which only grows.
3. A session is a candidate only when it has exactly one agent-role pane and that pane is dead. The
   pane must have been dead for `deadPaneGrace` (5 s): its exit hook may still be on its way, and a
   Continue may be about to respawn it. The age is tmux's `pane_dead_time`; if tmux reports none, the
   job's own first-seen clock (`firstSeen`, in memory: a restart only restarts the grace).
   tmux before 3.7 reports a pane dead once its terminal closes, before it has reaped the process,
   so a first sighting can have no exit status and no death time. The grace covers it: a later pass
   reads both, and the row is written from the reread in step 4.
4. For each candidate, under the session's own lifecycle lock (waited for at most `deadPaneLockWait`;
   a busy session is left for the next pass, never an error), it rereads the manifest and stops
   unless:
   - the manifest has no live switching flag (`state.TUISwitching`: a jump or a return to headless
     is replacing the process; a Pi launcher leaves the flag for up to 30 s),
   - no pending handoff holds the session (`Store.RequireNoHandoffFor`),
   - the agent row is not already `stopped`, or only an exit hook says so and the pane did not exit 0,
   - `RolePane` still reports the same pane ID dead (a Continue may have respawned it).

   Then it writes the row with `state.MarkAgentPaneDiedAt`.

Only the session's own lifecycle lock is taken, and nothing else is held while waiting for it, so the
master-then-worker lock order is not involved.

## The row it writes

`state.MarkAgentPaneDiedAt` is a sibling of `MarkAgentStoppedAt` (they share `markAgentStoppedAt`): state
`stopped`, activity `the agent process ended without reporting (exit N | signal N | an unknown
status)`, last kind `PaneDied` (`LastKindPaneDied`), running tools, subagents and the working and
blocked bookkeeping cleared, one `stopped` event in `state.jsonl`. `RelaunchFailed` says a relaunch
failed after a deliberate stop, which is not what happened here. No feed message is added. The next
hook from a process that does start (a Continue) overwrites the row.

A pane that did not exit 0 is also recorded as a death (`died_at`), which `worker-attention` tells the master about
(`worker-attention.md`).

## Boundaries

- It only ever moves a row to `stopped`. It never restarts, kills or respawns anything.
- It reads `pane_dead_time`; tmux versions that report none fall back to the first-seen clock.
- A session whose agent pane is gone (not dead) or ambiguous is left alone: `RolePane` reports
  `ErrRoleNotFound` or `ErrRoleAmbiguous`.
