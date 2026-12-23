# Handoff pass rules

Moved out of `SKILL.md` unchanged to keep it under its line cap.

A pass that is cancelled (the daemon is stopping) or runs out of its budget records nothing: `cutShort` makes `rejectHandoff` and a member's `fail` return the error unsaved, so the next pass or daemon retries and only the record's own deadlines end a member. A real tmux error still fails the member or rejects the request.

A member's wall-clock deadline (15 s stopping, 60 s starting) is the last test of a pass, after the success signals: a late pass (daemon down, machine asleep, a long lock wait) still moves a stopped member on to its launch and still accepts a confirmed replacement. A dead replacement pane fails at once. `HandoffJob.Run` logs a pass error (when it changes, else once a minute) and keeps ticking; returning would leave the daemon sleeping a backoff that only grows.

A member is quiet at a recorded `idle` or `done` with no sub-agent, background task or scheduled wakeup left (`workAfterTurn`, `references/turn-end.md`); one that still has some after `handoffSettleTimeout` rejects the handoff with the cause and the way out. `handoffQuiet` folds a `starting` row itself with `state.MarkSessionObservedAt` (as `settledActivity` does), because only a client's tracker snapshot does so otherwise and a handoff has to run with none open; the fold's own grace period still holds a session that started a moment ago.

A handoff holds at most `state.MaxHandoffMembers` (32) members. Every member carries a note, so the cap on notes bounds the record; the master's worker registry is not bounded (stopped workers stay registered until pruned), so a master with more registered workers can still hand off the live ones.
