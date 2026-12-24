# Headless Pi workers

A Pi worker's pane runs `qm agent pi` (hidden; `internal/piheadless`), which
supervises `pi --mode rpc` (JSON lines on stdin and stdout) with the TUI's flags: the
Questmaster extension (`-e`), name, system prompt, model and `--thinking`. Mode,
`ctl.sock`, `qm worker tui`, the answer path and the empty pane are the Claude workers'
(above); this section is what differs. Pi exits when its stdin closes; stderr goes
to a 1 MiB `pi-headless.log` in the runtime dir.

- **Conversation id.** The launcher picks it up front (`--session-id <uuid>`, or the
  resume id) and writes it to the manifest (`resume_id`, `pi_session_id`) before Pi
  starts, so a jump or restart at any moment resumes the right session.
  `--session-id` resumes the cwd's session with that id or creates it. There is no
  `launcher-child.pid`: Pi's socket is found from the runtime dir. The launcher
  takes `launcher.Lock` like Claude's, and `Start` refuses a state root whose
  `ctl.sock` path is over the socket limit.
- **Messaging** is the extension's `pi.sock`, unchanged: it runs under RPC and a
  frame on an idle worker starts a turn (`accepted`; `steer` into a running turn is
  the extension's own). A headless send never falls back to tmux keystrokes.
- **Queued cards** (`pi-queued.json`, in the runtime dir). A frame becomes a custom
  message with `pi.sendMessage(..., {deliverAs: "steer"})`, which during a turn goes
  into Pi's agent queue with no text kept, so `clear_queue` cannot return it. The
  extension therefore lists every card it accepted (also those held across a
  compaction) from acceptance until Pi's `message_start` for it (matched by custom
  type and text, one entry per start), or until Pi refuses it. The list is the file
  `{"messages":["..."]}`, 0600, replaced whole (temp file and rename) on every
  change and removed when empty and at `session_start` and `session_shutdown`; it
  holds at most 64 cards and 1 MiB of text, and a card past either bound is still
  delivered but not listed. The launcher removes a leftover file at start, and reads
  it only after a successful `clear_queue` (a private regular file owned by the
  user, at most 2 MiB, never followed through a symlink). The extension is a hook
  asset: a worker running an installed copy that predates this lists nothing until
  the hooks are reinstalled.
- **First turn** is the RPC `prompt` after `get_state`. A refused prompt is reported
  to the master, since no hook fires for a worker that never started.
- **Model and effort** come from `get_state`: `actual_model` is `provider/id`,
  `actual_reasoning_effort` is `thinkingLevel`.
- **Dialogs.** An extension's `select`, `confirm`, `input` or `editor` call arrives
  as `extension_ui_request`; the launcher holds it as a question (reported like
  Claude's, up to 4 open, more cancelled) and answers with
  `extension_ui_response`: `{"value":...}` for select, input and editor,
  `{"confirmed":bool}` for confirm, `{"cancelled":true}` to cancel. Select and
  confirm take an option (label or number; confirm also `y`/`n`/`true`/`false`) and
  refuse anything else, leaving the question open (`launcher.Question.OptionsOnly`).
  A dialog's own `timeout` drops the question, since Pi resolves it silently.
  `notify`, `setStatus`, `setWidget`, `setTitle` and `set_editor_text` need no reply
  and are ignored. A dialog that arrives while the run is stopping is cancelled,
  not reported. An answer's write to Pi gives up after `answerGrace` (5 s) with an
  error and the question stays open, so a Pi that stopped reading cannot hold the control
  goroutine, which also serves `qm worker tui`. Only the worker's master or the user answers, as for Claude, and
  `worker-attention` is quiet only while the held-question marker exists. Pi's
  `waiting_for_user` pane event is not used: it also fires for an `ask_user` tool
  that never raises a dialog, which must still alert.
- **Jump to the TUI** stops Pi in order (cancel dialogs, `clear_queue`, `abort`, each
  waited up to 2 s; the cancels of dialogs that arrived meanwhile finish, up to 1 s;
  close stdin; then SIGTERM, SIGTERM, SIGKILL a second apart, as Pi
  ignores a first SIGTERM once it is shutting down), records `mode: tui`, replies,
  then `exec`s `pi <session flags> --session-id <id>` in the same pane. If the session
  file holds no user message (Pi never took the assignment, or it was a slash
  command), `-- <prompt>` is appended so the TUI is not left idle. Queued messages
  would otherwise be lost, so the jump carries them: once `clear_queue` has
  succeeded, the steering and follow-up text it returns (what RPC `steer` and
  `follow_up` queued) followed by the cards the extension listed (below) that Pi did
  not report, each message once (equal after trimming), are appended to that `--`
  prompt (after the assignment, joined by blank lines, up to 64 KiB of whole
  messages, the rest logged as dropped). A failed or unanswered `clear_queue`
  carries nothing, since the queued messages would still run, and the jump still
  completes; an unreadable card list loses only the cards. Pi's
  `session_shutdown` hook would mark the worker `stopped` and the TUI's `session_start`
  `starting`, so the launcher sets the switching flag first (`state.MarkTUISwitching`;
  the hook then leaves the row alone; recording the mode clears the flag, and a failed
  record clears it too) and seeds
  `starting` (`state.SeedAgentStartingAt`) after it records the mode: the row never reads
  as a death meanwhile. A Pi TUI runs the first
  prompt it is given (the unrecorded assignment, the queued messages) and gets no
  carry-on prompt; Claude's is in `references/headless-claude-jump.md`.
- **Closed mid-turn.** When the launcher is stopped by a signal (its pane closed),
  `turnInFlight` asks Pi `get_state` (the whole probe, write included, bounded at
  `busyGrace`, 1 s: a Pi that stopped reading would block the write, and the stop that
  follows closes stdin to free it) whether it is
  streaming, compacting or holding queued messages, and if so `Options.ClosedMidTurn`
  adds the "pane closed mid-turn" feed entry before the child is stopped. An
  unanswered `get_state` counts as idle: nothing is recorded rather than guessed.
- **A failed turn and Continue.** An expired login ends the turn with `agent_end`
  carrying an error, and the extension leaves the row `blocked` with `Error: ...`
  while Pi keeps running. Continue (a live pane) resets that row to `starting` through
  `reattach`; see "A failed turn survives a Continue" in `SKILL.md`.
- **Hooks** are unchanged and drive state, narration, actions, reports, health and
  `worker-attention`. Pi's extension also forwards each completed `thinking`
  block (a master's too: its row and chat show it) as a `thinking` feed entry (`workerfeed.KindThinking`):
  capped, credentials redacted, stored in `thinking.jsonl` beside `state.jsonl` (own
  256 KiB cap, one rolled file; deleted with the session's state dir), never in
  `state.jsonl`. Claude's thinking text (read from the transcript by the hook) and
  Codex's reasoning summaries are recorded the same way, so all three harnesses reach
  the app by one path. `qm worker log` and `qm session read` show it as `[Thinking]` lines, counted
  by their limits; `--no-thinking` leaves it out. A Pi worker's `qm session read` returns Pi's own
  recent lines, which carry none, so the newest five thinking entries follow them
  (`message.recentSideEntries`, with the mode entries). The app's `worker_feed` request
  sets `include_thinking` to get it, with a `thinking_cursors` map beside `cursors` (`workerfeed.ReadSinceWithThinking`): each
  worker's thinking log is read like `state.jsonl` (a bounded tail the first time, then
  at most 256 KiB a pull, `has_more` set by either file), and thinking joins the
  first-load entry budgets. Pi's, Codex's and Claude's thinking all advance `last_chat_at`
  and set the plate's latest line in the same state write (`state.NoteThinking`), so
  the app pulls the feed when a block lands.
- **TUI inbox wait.** Pi has `Runtime.InboxReady` too: ready once `pi.sock` exists and
  accepts a connection (no frame is sent). The jump holds the delivery lock until
  then, as for Claude, so a send during the TUI's start-up goes over the socket
  (`accepted`), not into the pane.
