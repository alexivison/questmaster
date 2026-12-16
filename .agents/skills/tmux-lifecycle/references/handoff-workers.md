# Worker-only handoff

`questmaster session handoff --workers --notes-file` hands off only the workers its notes name
(`Handoff.WorkersOnly`; `workers_only` in the record and in `--status`: additive, no
`ServeProtocolVersion` bump). Each named worker keeps its session ID, cwd and PR watches
and starts a fresh conversation from its note at an idle turn boundary, as in a full
handoff. A stopped named worker stages its note for its next Continue.

## Queueing

`QueueHandoff(ctx, masterID, notes, workersOnly)`. The flag is explicit so a full handoff
that forgets the master's note still errors. In worker-only mode `handoffMembers`:

- refuses a note for the master (`takes no note for master`);
- refuses a session that is not in `master.Workers` (`is not a worker of master`), which
  covers an unknown ID and another master's worker;
- skips unnamed workers before reading their manifest or tmux state, so a broken
  unrelated worker cannot block the request;
- does not require the master to be a built-in harness or to have a live pane.

The record is still one per master, keyed by the master's ID, so a second request while
one is pending (either kind) is refused with `ErrHandoffInProgress`. Its first member is
not the master; `readHandoff` checks the record shape both ways.

## Running

`MasterLed()` is false for a worker-only handoff, so there is no master to wait for:

- `advanceHandoff` does not fail workers for a master that never started;
- `HandoffJob.advance` takes the master's lifecycle lock and then the next unfinished
  member's, as it does behind a ready master;
- `beginHandoff` re-derives only the named workers and rejects on any change;
- `finishHandoff` ends `complete`, `partial` (some member failed) or `failed` (every member
  failed; a full handoff is also `failed` when the master did not start).

## What a pending handoff holds

`Handoff.Holds(sessionID)`: a full handoff holds the whole group, a worker-only one only its
members (from the moment it is queued until it finishes). `Store.RequireNoHandoffFor(masterID,
sessionID)` is the per-session gate, used for message delivery to a member, a member's own
`send`/`report`/broadcast (`message.requireSenderFree`, since the recipient check does not
see it), Continue, delete of a worker, `worker tui`, `worker headless`, and `Start` of a worker under the
master (held only by a full handoff). `Store.RequireNoHandoff(masterID)` stays the any-pending
gate: queueing, and deleting a master, which cascades over its members.

Only a running daemon's handoff job resolves a record, and after a reboot or `qm daemon stop`
none may be running. So a refusal (`ErrHandoffInProgress`, whose text names `qm session handoff --status`)
that reaches `session continue`, `session delete`, `send`, `worker tui`, `worker headless` or `worker spawn` also calls the handoff
daemon ensure (`ensureDaemonOnHandoffGate`, wrapped in `NewRootCmd`), best effort: the refusal
is still returned, and a daemon that will not start is only noted on stderr. There is no cancel
command; a record that does not decode stays until the job can read it.

The latest finished handoff, kept at `<state>/<master>/handoff.json`, is overwritten by a
worker-only one, and `--status` shows whichever finished last.
