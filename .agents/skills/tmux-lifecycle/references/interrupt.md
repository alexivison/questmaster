# Pausing a session (`session.interrupt`)

Pause means stop the running turn, as Esc does in the terminal. There is no paused state, nothing is held and
nothing resumes: the session goes idle and carries on when anything messages it.

Code: `internal/interrupt`, the serve mutation in `internal/serve/session_interrupt.go`. It runs in the daemon (like
`session.send`); there is no CLI command. Harness facts below were seen on Claude Code 2.1.358 and Pi 1.6.1 on
2026-12-28. Codex facts are from its source (rust-v0.172.0): no live Codex session has confirmed them.

## Wire

`{session_id, include_workers?}`, reply `{session_id, results: [{session_id, outcome, reason?, restored_text?}]}`, the named session
first. `restored_text` is the user's stopped message, taken back out of a Claude TUI ("Text Claude puts back", below). `include_workers` matters for a master only. An unknown session is `session_not_found`; a shell is an error. A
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
| headless (Claude, Codex, Pi, ACP) | `interrupt` op on `ctl.sock` | no launcher, or one from an older build |
| Claude TUI | Escape to the agent pane | the screen shows no running turn while the row says working: unsent text, a dialog, vim insert mode |
| Codex TUI | `turn/interrupt` on the session's app-server | no app-server (a plain legacy TUI) |
| Pi TUI | `{"id","interrupt":true}` on the extension's `pi.sock` | compacting, a prompt open, an extension from an older build |

The headless ops leave the harness running and its stdin open:

- **Claude** (`claudeheadless.pause`) sends the stream-json interrupt and drains: each queued message that starts a
  turn is interrupted too. A turn cut this way is no failure (`pausing`; a late `aborted` result is dropped too).
- **Pi** (`piheadless.pause`) sends RPC `abort` without `clear_queue`: what was sent to Pi stays for its next turn.
  Refused while compacting, since an abort cancels the compaction and the held messages would start a turn.
- **Codex** (`headless.pause`) sends `turn/interrupt`. Refused while the thread is still starting.
- **ACP** (`acpheadless.pause`) sends `session/cancel`, which stops the turn and what was folded into it.

**Escape** (`claudeTUI`) goes only while `tuiscreen.ClaudeTurn` positively shows a running turn (`esc to interrupt`
under the input box, the box empty), checked under the pane's send lock before every key. An idle screen under a
working row is refused, not pressed: Escape there opens the rewind menu or clears text.

## Queued messages

The session's delivery lock is held for the whole interrupt, so a message Questmaster sends meanwhile is delivered
after it, and may start a turn.

- **Claude** starts a queued message as a new turn once the current one stops, so the drain stops that one too. The
  message stays in its history, unanswered. A second Escape within milliseconds puts typed queued text back into the
  input box instead, hence `escapeSettle`. A prompt Claude had not answered can come back into the box (below).
- **Pi TUI**: `ctx.abort()` puts typed queued text back into the editor and drops queued custom cards, so the
  extension adds each card back once (`triggerTurn: false`) and reports it taken. Only the cards it still tracks (64)
  come back. Plain Esc in a Pi TUI drops them; Pause does not.
- **Codex** drops input steered into a turn that it had not read. A send into an active turn leaves `codex-steered`
  (the turn ID) in the runtime dir, and pausing that turn says the message may not have been read.

## Text Claude puts back (`interrupt/restore.go`)

Stopped before it answered, a Claude TUI puts the prompt back into its input box and drops it from its conversation
(seen on 2.1.358, 2026-12-29). Text in the box holds every later send, so the drain takes it out and returns it as
`restored_text`. Seen the same day:

- Prompts sent close together come back together, joined by a line break. A paste of several lines, or a long one,
  comes back as its `[Pasted text #N +M lines]` chip.
- A message from Claude's native socket never comes back into the box; its turn just ends "Interrupted". One queued
  behind a prompt that does come back runs as the next turn **under** the text, and Claude shows no running hint over a
  box with text.
- A pause while Claude is thinking also puts the prompt back, and no `assistant` line is written then: a real reply's
  thinking and text lines appeared only once the message was complete, and against a stand-in API that ended a thinking
  block and stalled, none appeared before or after Escape.

**The text** comes from the transcript (the row's `ClaudeNarrationPath`, its last 4 MiB), never from the screen: the
`user` lines of origin `human` with no `assistant` line after them, a sole paste unwrapped (`conversation.ExactPrompt`).
A line holding only thinking does not count as one (`onlyThinking`), should a version write it early.
A prompt with an image, or typed around a paste, is left alone.

**Only the user's own words** are taken (`usersOwn`): `conversation.Classify` must call each one the user's, a master's
conversation must hold it, and a worker's must be neither its `initial_prompt` nor its launch's handoff note. What
Questmaster typed or launched with stays in the box, with the reason that says so.

**Clearing** is Ctrl+C, pressed under the pane's send lock only while the box holds exactly that text
(`tuiscreen.InputBox` is `BoxHolds`; a chip is matched by its line breaks alone). It clears any draft whole, cannot be
rebound, and Up recalls it. Under a running turn it stops the turn and keeps the text, so a box that still holds it gets
another press, up to 3. A second press within Claude's double-press window exits it, so each press waits `clearWatch`
(1 s) unless the box empties sooner, and the drain goes on only once `ctrl+c again to exit` is gone, which also hides
the running hint. Not Esc Esc: on an empty box it opens the rewind menu. Ctrl+L only redraws. A `send-keys` that fails
after the check may still have delivered the key, so the box is looked at all the same.

| The box after | Result |
| --- | --- |
| empty | the drain goes on; `interrupted` with `restored_text`, and a reason for an app that drops the text (press Up) |
| still the text | `requested`, no `restored_text` |
| anything else, or without the text after a failed `send-keys` | `requested` with `restored_text`: a second copy loses nothing |

The master's conversation entries of a returned text get a `withdrawn` receipt (`state.WithdrawConversationAt`), so the
chat does not show it too. An abandoned branch is not read otherwise: a message left in the box stays in the chat.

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
socket's 30 s mutation timeout. A Ctrl+C already sent is still
watched past that (up to 1.7 s). The master goes first, then the workers, four at a time. A worker not reached in time
is refused.
