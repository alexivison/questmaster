# Pausing a session (`session.interrupt`)

Pause means stop the running turn, as Esc does in the terminal. There is no paused state, nothing is held and
nothing resumes: the session goes idle and carries on when anything messages it.

Code: `internal/interrupt`, the serve mutation in `internal/serve/session_interrupt.go`. It runs in the daemon (like
`session.send`); there is no CLI command. Harness facts below were seen on Claude Code 2.1.358 and Pi 1.6.1 on
2026-12-28. Codex facts are from its source (rust-v0.172.0): no live Codex session has confirmed them.

## Wire

`{session_id, include_workers?}`, reply `{session_id, results: [{session_id, outcome, reason?}]}`, the named session
first. `include_workers` matters for a master only. An unknown session is `session_not_found`; a shell is an error. A
session that cannot be paused is a `refused` result and fails no other.

- `interrupted`: the turn was seen to end, or the harness acknowledged it. A `reason` only when the user should know
  something (queued messages stopped, a message possibly unread).
- `requested`: sent, not confirmed. The reason says what is unknown.
- `idle`: no turn was running; nothing sent. A stopped session and a dead pane are idle.
- `refused`: nothing sent. The reason is one plain sentence for the user.

A session waiting on a question, a prompt or a dialog is refused (`waiting`): an interrupt would answer or dismiss it.
A row blocked by a failed turn waits on nothing.

## Routes

| Session | Route | Refused when |
| --- | --- | --- |
| headless (Claude, Codex, Pi) | `interrupt` op on `ctl.sock` | no launcher, or one from an older build |
| Claude TUI | Escape to the agent pane | the screen shows no running turn while the row says working: unsent text, a dialog, vim insert mode |
| Codex TUI | `turn/interrupt` on the session's app-server | no app-server (a plain legacy TUI) |
| Pi TUI | `{"id","interrupt":true}` on the extension's `pi.sock` | compacting, a prompt open, an extension from an older build |

The headless ops leave the harness running and its stdin open:

- **Claude** (`claudeheadless.pause`) sends the stream-json interrupt and drains: each queued message that starts a
  turn is interrupted too. A turn cut this way is no failure (`pausing`; a late `aborted` result is dropped too).
- **Pi** (`piheadless.pause`) sends RPC `abort` without `clear_queue`: what was sent to Pi stays for its next turn.
  Refused while compacting, since an abort cancels the compaction and the held messages would start a turn.
- **Codex** (`headless.pause`) sends `turn/interrupt`. Refused while the thread is still starting.

**Escape** (`claudeTUI`) goes only while `tuiscreen.ClaudeTurn` positively shows a running turn (`esc to interrupt`
under the input box, the box empty), checked under the pane's send lock before every key. An idle screen under a
working row is refused, not pressed: Escape there opens the rewind menu or clears text.

## Queued messages

The session's delivery lock is held for the whole interrupt, so a message Questmaster sends meanwhile is delivered
after it, and may start a turn.

- **Claude** starts a queued message as a new turn once the current one stops, so the drain stops that one too. The
  message stays in its history, unanswered. A second Escape within milliseconds puts typed queued text back into the
  input box instead, hence `escapeSettle`. A prompt Claude had not answered can come back into the box; it is left
  there and the reason says so.
- **Pi TUI**: `ctx.abort()` puts typed queued text back into the editor and drops queued custom cards, so the
  extension adds each card back once (`triggerTurn: false`) and reports it taken. Only the cards it still tracks (64)
  come back. Plain Esc in a Pi TUI drops them; Pause does not.
- **Codex** drops input steered into a turn that it had not read. A send into an active turn leaves `codex-steered`
  (the turn ID) in the runtime dir, and pausing that turn says the message may not have been read.

## The row and the master

Every route ends the row `idle`, activity `Interrupted`. Claude's and Codex's `Interrupt` hooks write it, and Pi's
`agent_settled` with `stopReason: aborted`. A row still `working` a second later (an install without the hook) is
written by `state.MarkInterruptedAt`, which leaves a turn that began after the interrupt.

A pause that stopped a worker's turn, or may have (`interrupted`, `requested`), acknowledges its current
instructions (`silent_alerted_for`), so `[WORKER SILENT]` does not wake the master to undo it; new instructions re-arm
the alert. An `idle` worker keeps its alert, since nothing was paused there, so it may still wake a master paused with
its group. An interrupt from anywhere else still alerts.

## Bounds

One session takes at most 10 s, locks included, and a group at most 22 s (`sessionBudget`, `groupBudget`), inside the
socket's 30 s mutation timeout. The master goes first, then the workers, four at a time. A worker not reached in time
is refused.
