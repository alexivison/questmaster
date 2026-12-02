# Headless Pi workers

A Pi worker's pane runs `qm agent pi` (hidden; `internal/piheadless`), which
supervises `pi --mode rpc` (JSON lines on stdin and stdout) with the TUI's flags: the
Questmaster extension (`-e`), name, system prompt, model and `--thinking`. Mode,
`ctl.sock`, `qm tui`, the answer path and the empty pane are the Claude workers'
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
  not reported. Only the worker's master or the user answers, as for Claude, and
  `worker-attention` is quiet only while the held-question marker exists. Pi's
  `waiting_for_user` pane event is not used: it also fires for an `ask_user` tool
  that never raises a dialog, which must still alert.
- **Jump to the TUI** stops Pi in order (cancel dialogs, `clear_queue`, `abort`, each
  waited up to 2 s; the cancels of dialogs that arrived meanwhile finish, up to 1 s;
  close stdin; then SIGTERM, SIGTERM, SIGKILL a second apart, as Pi
  ignores a first SIGTERM once it is shutting down), records `mode: tui`, replies,
  then `exec`s `pi <session flags> --session-id <id>` in the same pane. If the session
  file holds no user message (Pi never took the assignment, or it was a slash
  command), `-- <prompt>` is appended so the TUI is not left idle. `clear_queue`
  returns the steering and follow-up text Pi tracked (RPC `steer` and `follow_up`);
  the jump appends it to that `--` prompt (after the assignment, joined by blank
  lines, up to 64 KiB of whole messages, the rest logged as dropped). A failed or
  unanswered `clear_queue` carries nothing and the jump still completes. A card the
  messaging extension sent mid-turn goes into Pi's agent queue without that tracking,
  so a jump still discards it. Pi's
  `session_shutdown` hook marks the worker `stopped` and the TUI's `session_start`
  `starting`, as for any restart.
- **Hooks** are unchanged and drive state, narration, actions, reports, health and
  `worker-attention`. A Pi worker's extension also forwards each completed `thinking`
  block (not a master's) as a hidden `thinking` feed entry (`workerfeed.KindThinking`):
  capped, credentials redacted, stored in `thinking.jsonl` beside `state.jsonl` (own
  256 KiB cap, one rolled file; deleted with the session's state dir), not in
  `worker_feed` or `qm chat`, shown by `qm chat --thinking`.
- **TUI inbox wait.** Pi has `Runtime.InboxReady` too: ready once `pi.sock` exists and
  accepts a connection (no frame is sent). The jump holds the delivery lock until
  then, as for Claude, so a send during the TUI's start-up goes over the socket
  (`accepted`), not into the pane.
