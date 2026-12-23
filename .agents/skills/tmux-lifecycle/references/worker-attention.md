# Alerts about a worker that stalled, finished without reporting, or died

Code: `internal/workeralert`, `internal/state/worker_alert.go`, `trackTurnEnd` in `cmd/hook.go`. The job's passes, routing,
held deliveries and the blocked alert are in `SKILL.md`. The alerts here only tell the master: nothing restarts, nudges or
stops the worker. They read recorded state, so they hold for Claude, Codex and Pi, headless and TUI.

## `[WORKER INACTIVE:<id>]`

The row has stayed `working` for 30 minutes without reported activity. Hooks record work events in `last_work_activity`;
older state uses the latest of `last_event` and `working_since`. The durable `inactivity_alerted` flag clears on the next
work event or when work ends.

## `[WORKER SILENT:<id>]`

All of these hold, and have for `silentGrace` (1 minute):

- the row is `idle` or `done` (or a `starting` row no turn followed);
- its own turn ended after the master's latest instructions (`turn_ended_at`);
- it has not reported since them. A held report is not recorded, so it does not count;
- nothing runs past the turn (`PaneState.WorkRunning`); the minute starts again when the last of it ends (`work_ended_at`).

A worker with a PR watch or a scheduled wakeup (`session_crons`) is probably waiting on purpose and gets the inactivity
threshold, 30 minutes.

Instructions are the latest `instructions` exchange, else the spawn prompt (`briefed_at`, taken before the worker starts,
so no report can be older). A worker spawned without a prompt and never messaged has none. The user's own messages are
not instructions. Any message from the master counts, thanks included, so a worker that answers one without reporting
raises the alert; the master prompt says to ignore it then.

One alert per instruction: `silent_alerted_for` holds the instructions told about, so a restart of the daemon or another
silent turn does not repeat it. A handoff keeps it, with `briefed_at`.

The text says whether the turn finished or was interrupted and gives one bounded line of the last message, only one
said after the instructions.

## `[WORKER STOPPED:<id>]`

A death is what a process writer records in `died_at`:

- `recordWorkerFailure` for a launcher that ended with an error (the harness exited, crashed or was killed);
- `MarkAgentPaneDiedAt` for a dead pane, unless it exited 0 (a TUI the user quit). That includes a row an exit hook
  already called stopped while the pane was killed or failed: a killed headless launcher's harness reads the end of its
  input and exits as if quit. `died_at` is then the pane's death time, so one death keeps one time;
- `MarkAgentStoppedAt` for a relaunch that stopped the old process and could not start the new one.

A harness's own exit hook (`SessionEnd`, `session_shutdown`) is a quit, not a death, and clears `died_at`, as does a
row that runs again. Close and delete take the session out of the live inventory, and so does a tmux server that goes
away, so none of them alerts. `death_alerted_for` acknowledges one death; the next is told again.

The alert gives the error and says whether the worker had reported since its latest instructions.
