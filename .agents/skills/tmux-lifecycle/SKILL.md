---
name: tmux-lifecycle
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). Rules for Questmaster's tmux routing, hook notifications, server inventory, manifests, runtime directories, headless worker launchers and session close/delete/prune lifecycle in the Go backend (internal/tmux, tmuxroute, session, state, daemon, launcher, claudeheadless, piheadless, and the continue, delete, prune, tui and tmux audit commands). Read before changing how sessions are created, found, closed, deleted or audited.
---

# Questmaster tmux routing and session lifecycle

The always-needed tmux rules (name the server and the exact session on every call, `tmux.SessionTarget`, the pane by its `NewSession` ID, TMUX variables stripped, the default server has no operational route) are in the root `AGENTS.md`. This file holds the detail behind them. When it and the live code disagree, trust the code.

- **Every tmux call names its server and its session exactly.** New sessions
  use `tmux.DefaultServer()` (`-L questmaster`, or the validated development
  label); existing sessions use the `tmux_server` recorded in their manifests
  through `tmuxroute.Router`. Missing ownership and explicit `default` are
  errors for targeted actions; aggregates treat them as stopped and omit them
  from route/handle discovery. `qm tmux audit --backfill` upgrades stopped
  manifests to `questmaster`.
  Commands run without TMUX, TMUX_PANE and TMUX_TMPDIR, which describe the
  caller's own server.
  Session panes receive their recorded label as `QUESTMASTER_TMUX_SERVER`; dev
  panes also receive `QUESTMASTER_TMUX_LABEL` for new CLI creations. Session targets are
  `tmux.SessionTarget` (`=name:`),
  never a bare name, which tmux matches by prefix. A session's pane is targeted
  by the ID `NewSession` reports, never by index: nothing assumes window or pane
  index 0, since a server may set base-index or pane-base-index. The caller's
  own pane counts only when TMUX names this server (`callerSession`).
- `tmux-servers.json` under the state root records every named label used for
  creation before `new-session`. Production routers load these labels on
  construction, so a corrupt manifest cannot hide a former dev server from
  prune. `Router.CompleteInventory` refreshes the labels and rejects an
  unreadable record or an unavailable server. Status without a readable
  manifest uses this dedicated inventory. Audit adds
  the read-only default observation. Prune and manifest-less deletion use
  `AuditInventory`: prune preserves IDs live on default, and deletion refuses
  a matching default session before making any changes. Both refuse a failed
  default probe. Audit reports incomplete inventory as `gate="unknown"` with `inventory_error`; with a
  complete server view, prune can remove old corrupt manifests.
- **A session's runtime files live in its manifest's `runtime_dir`**, an
  owner-only `<state root>/runtime/<id>` (`state.NewRuntimeDir`,
  `state.EnsureRuntimeDir`, files through `state.WriteRuntimeFile`). The tmux
  session carries it as `QUESTMASTER_RUNTIME_DIR` for the Pi extension; readers
  take the path from one of the two, never from the ID. The dedicated server
  loads a global `session-closed` hook from the regenerated
  `<state root>/tmux/enforced.<label>.conf`; its Go handler holds the lifecycle lock
  and skips a recreated or moved session. That file also enforces the root
  ownership marker and server lifetime settings after the user-editable
  shared `questmaster.conf`. Each label has its own `reload.<label>.conf`, which
  sources the user and enforced files in one tmux command. Config reload and
  restart refuse running servers with a missing or foreign root marker. A manifest
  without the field predates it and keeps its old path until the session stops
  (`Manifest.RuntimeDirOrLegacy`, the one legacy branch).
- **Every agent launch goes to tmux as a short command that runs a private
  script**, `launch.sh` in the runtime dir (`stageLaunchCommand`): Start,
  Continue, the restart of an exited agent and handoff, masters and workers,
  TUI and headless. The launch command carries the whole system prompt with the
  project memory note, and shell quoting can quadruple a note full of
  apostrophes, so it can pass the roughly 16 KB tmux accepts in one argument
  ("command too long"). A launch path that calls `RespawnPane` for the agent
  stages first. The launch shell opens the script, unlinks it, then runs the
  same command from the same directory and environment. Restarting an exited
  agent in a session with no private runtime allocates one for the script.
- For a daemon consumer that needs a built-in tmux hook, register its name in
  `forwardedHooks` in `internal/tmuxconfig/hook_notifications.go`. Generated
  hooks write a marker per server and hook name under the state root. Swift
  consumers opt in to `tmux_hooks` through
  `UnixSocketServeClient(connection:includeTmuxHooks:)` and read
  `RuntimeUpdate.tmuxHooks`. Read current tmux state on `refresh` or when a
  notification matches the server and hook. Notifications are coalesced by
  server and hook. Read target IDs from tmux. `session-closed` is the first
  forwarded hook and also has its lifecycle handler described above.
- **Closing is not deleting.** `SessionClosed` preserves the manifest and the
  master's `workers` membership, so stopped workers remain in the tracker and
  Worker Log and a master Continue can resume them (including on reattach).
  Delete and prune deregister workers before removing their manifests;
  `message.Service.Workers` prunes entries with neither a manifest nor a live
  session. Cascade reads only the master's list, so workers deregistered by
  older close hooks need one manual Continue each to restore membership.
  The close handler rewrites its own manifest through `Store.Update` to signal
  the daemon's liveness watcher; runtime-directory removal alone is not watched.
- The daemon's `worker-attention` job inventories recorded servers once per pass
  and reads hook state for live, registered workers with a live owning master.
  Both sessions must use supported harnesses. With no eligible registered
  pair, it skips tmux and reports no work. An unavailable tmux command cannot
  keep an otherwise idle daemon alive.
  Hook state holds one `blocked_since` token and `blocked_alerted` acknowledgement
  per episode, so pending alerts survive a daemon restart. Messages wait while the
  master is busy. Each transport rechecks the pending episode at submission.
  Subagents temporarily waking a blocked parent preserve its unanswered episode.
  The job alerts once when a worker remains `working` for 30 minutes without
  reported activity. Hooks record work events in `last_work_activity`.
  Older state uses the latest of `last_event` and `working_since`. The durable
  `inactivity_alerted` flag clears on the next work event or when work ends.
  A held delivery defers further sends to that master until the next pass.
  A pass resumes after its last visited row when its budget expires, so slow sends
  cannot indefinitely starve later masters. Delivered episodes awaiting their
  state acknowledgement are retained only for registered live workers and retry
  the acknowledgement without resending. These daemon acknowledgements poll a
  nonblocking flock; cancelled attempts retain no background lock waiters.
  Blocked alerts include the worker's recorded server and exact session target
  for manual inspection of a native dialog; they do not answer the dialog.
- **The user's default server has no operational route.** `ProbeDefaultSessions`
  is the one remaining reader, used by audit, stopped-manifest backfill and
  cleanup guards to detect managed sessions that remain there. It runs only `list-sessions` through
  an explicit socket path computed from `TMUX_TMPDIR` (or `/tmp`) and the uid;
  default is never a router handle or part of operational lifecycle/messaging
  inventory. Cleanup only preserves or refuses its sessions; it cannot mutate them.
  A missing socket is empty; a failed probe makes the audit gate unknown.
  `qm tmux audit --backfill` alone writes: read manifests directly, never route
  missing ownership, take one complete live snapshot and abort before all
  writes if it fails,
  then hold each lifecycle lock while rechecking dedicated liveness. Rewrite
  only stopped absent/default ownership to `questmaster`, ignoring the dev
  label. Preserve resume IDs, watches, runtime paths and manifest age; report
  updated/live/already-set/failed counts,
  and keep it idempotent.

## Session handoff

`questmaster handoff --notes-file` stages a master and its live workers under
their existing session IDs. A daemon job waits for idle turn boundaries and
rechecks membership and exact panes before replacing the master, then each
worker. It keeps the old native resume IDs for recovery. A staged note for a
stopped worker is used by the next Continue that launches that worker.

The durable record under `handoffs/` holds sends while pending. The group
handoff lock excludes a cutover from hook writes and message submission.
Lifecycle operations take the master and then the worker lock before the
handoff lock. A distinct launch ID in the manifest and in the pane
environment rejects hooks from the previous process. The daemon waits for
the outgoing pane process to exit before starting the replacement, then
checks the first-turn hook and the new native ID. The session manifest,
worker registry, PR watches, artifact links and Worker Log retain their
Questmaster IDs across the pane process replacement.

## Headless Claude workers

A Claude worker's pane runs `qm agent claude` (hidden; `internal/claudeheadless`),
which supervises `claude -p --input-format stream-json --output-format stream-json
--verbose --thinking adaptive --thinking-display summarized
--permission-prompt-tool stdio` plus the TUI's permission, settings, effort,
model, system-prompt and name flags. It prints
nothing to the pane and holds Claude's stdin open (Claude exits when it closes);
stderr goes to a 1 MiB log in the runtime dir. tmux still owns the process, so
close, delete, prune and audit are unchanged. Masters stay TUIs. A harness opts in
with `Runtime.Headless` (Claude and Codex do; Codex's launcher is under "Codex
app-server ownership"); `internal/launcher` is the harness-neutral half the next
harnesses reuse.

The launcher holds an exclusive lock on its runtime directory for its whole life
(`launcher.Lock`, as the Codex supervisor does), so two launchers never run for one
session. A launcher waits up to 15 s for one that is still stopping its Claude (a
Continue right after a close), then gives up; either way it never removes the
other's socket or pid file, and it opens (and truncates) the log only once it holds
the lock. It
chooses the conversation ID itself and starts Claude with `--session-id <uuid>`,
because Claude names the conversation only when the first turn arrives; a jump
before that still resumes the right one. On SIGTERM or SIGHUP (closing the tmux
session) it stops Claude the way a jump does, interrupt first, so a busy turn and
its tools stop promptly: stdin EOF alone does not stop a running turn. `Start`
refuses a headless worker whose `ctl.sock` path would pass the 103-byte limit.

- **System prompt and project memory.** A launcher's session flags (after `--`) are the
  TUI's from the same `BuildCmd`: the worker prompt, the memory guide and the framed project
  memory note (both only while memory is on) and the parent brief are one `--append-system-prompt` value (Claude, Pi), or Codex's
  `developer_instructions` on the app-server's `-c`, which `thread/start` and
  `thread/resume` never override. The launcher gives them to the headless harness and
  again to the TUI a jump execs, so every launch kind (spawn, Continue, restart, handoff,
  the jump of a stopped worker) reads the note and both switches exactly as a TUI worker
  does. Masters, and so the class voice, are never headless.
- **Mode** is `agents[].mode`, `headless` or `tui`; empty means `tui`
  (`Manifest.AgentMode`). Start sets `headless` for a worker whose harness opts in.
  Continue, restart and handoff keep it: headless resumes with `-p --resume`, a TUI
  as a TUI. `actual_model` and `actual_reasoning_effort` are the launcher's
  record from `system/init` (the model Claude reports; init reports no effort, so
  the `--effort` flag it was started with stands in). Continue and restart drop
  them (they rebuild `agents[]` from the launch request) until the new launcher
  records its own; handoff and the jump to the TUI keep them, so a TUI worker's
  row still shows what its headless run reported. The row carries `mode`, `model` and `reasoning_effort`
  (additive, no protocol bump).
- **Control socket** `ctl.sock` in the runtime dir (0600, path at most 103 bytes):
  one newline-terminated JSON request per connection (up to 256 KiB, 5 s to send).
  `{"op":"tui"}` replies `{"ok":true,"mode":"tui"}`; `{"op":"answer","text":"..."}`
  (text at most 32 KiB) replies `{"ok":true,"answered":true|false}`; a refusal is
  `{"ok":false,"error":"..."}`. The reply is flushed before the launcher's
  follow-up runs. The launcher also writes `launcher-child.pid`, which the Claude
  messaging socket lookup uses because the pane's own process is the launcher. A
  session record must still name the pane, and a headless send never falls back
  to tmux keystrokes.
- **Questions.** `--permission-prompt-tool stdio` makes Claude send a
  `can_use_tool` `control_request` before a tool that needs a person. The launcher
  allows every one but `AskUserQuestion` at once (a bare allow runs the tool as
  asked). `AskUserQuestion` is held open: the launcher reports the question and
  its options to the master through the normal report path (the Worker Log shows
  it) and the existing `AskUserQuestion` hook keeps the tracker row `blocked`.
  The report is the master's notice: once it has arrived the launcher marks the
  question held, and `worker-attention` does not alert for a headless worker's block
  while the marker exists (see **Held-question marker** below). Up to 4 are queued and reported in order, the
  oldest first; more are denied. A `result` event or a `control_cancel_request` drops
  them. The `control_response` is
  `{"behavior":"allow","updatedInput":{...input,"answers":{"<question text>":"<answer>"}}}`.
- **Held-question marker** (`internal/launcher/held.go`, harness-neutral). A
  launcher routes every question through `launcher.Held`: `Open` when it holds one,
  `Reported` only after its report to the master returned no error, `Close` on
  answer, cancel or expiry, `Clear` when the turn ends or before the launcher stops
  its harness, execs the TUI or exits. While a question is both open and reported,
  `question-held` (the launcher's PID) is in the runtime dir.
  `workeralert.headlessQuestion` withholds the blocked alert only for a headless
  worker whose `launcher.QuestionHeld(dir)` is true; a dead PID's marker is
  ignored and `NewHeld` removes a predecessor's. Any other block alerts as usual:
  a question whose report failed, an ask tool that bypasses the dialog path, an
  error. A new harness's launcher (Codex) must use `Held` and add its own test.
- **Answering** is a plain `questmaster send <worker> "<answer>"`: for a headless
  worker `Runtime.Send` offers the message (sender tag stripped) to the launcher's
  `answer` op first. With a question open it is the answer, delivery is
  `accepted`, and no turn starts; with none open it is an ordinary message. Only
  the worker's own master (a send or a broadcast tagged `[MASTER:<parent>]`) and
  the user (no sender, `[FROM:external]`) can answer; any other sender, such as
  another worker, a peer master or an alert, is an ordinary message and the
  question stays open. One
  question: the whole message is the answer. Several: one non-empty line per
  question in order, otherwise the send fails naming the count and the question
  stays open. An option label (any case) wins over a 1-based option number; other
  text passes through as free text. Multi-select is comma-separated, each part
  matched, joined with `, `. `launcher.Question` and `launcher.MatchAnswers` are
  harness-neutral: Pi's confirm and select prompts reuse them.
- **Delivery lock** (`Store.WithDeliveryLock`, `<id>.delivery.lock`, never
  removed) serializes one worker's deliveries against its switch to the TUI. It is
  the innermost lock: after the handoff lock (shared for deliveries) and the
  lifecycle lock. `message` takes it around every send and re-reads the manifest
  once it holds it, so a message that waited out a switch sees the mode the switch
  left.
- **Jump to the TUI** (`qm tui <id>`, serve mutation `tui`, both
  `session.SwitchToTUI`) holds the lifecycle lock and the delivery lock for the
  whole switch. The launcher forgets its child's pid, stops Claude (an interrupt
  ends a turn in flight and cancels an open question, then stdin closes, then
  SIGTERM and SIGKILL, each bounded), records `mode: tui`, replies, and `exec`s
  the TUI with the same flags in the same pane: `--resume <id>` once Claude has
  taken a turn, `--resume <ResumeID>` for an earlier conversation, otherwise
  `--session-id <id>` (a conversation that never started cannot be resumed), plus
  the first prompt when Claude never took it, so the assignment is not lost. A
  message that arrived meanwhile waits and is delivered to the TUI over its
  socket: the switch keeps the delivery lock until the TUI's Claude session
  record and socket exist (`Runtime.InboxReady`, polled; bounded at 10 s). A
  timeout is logged and releases the lock, and that message then takes the
  keystroke fallback, which a TUI still starting can drop the Enter of. A TUI
  never switches back, and a TUI worker is a no-op. If the reply is lost to the exec, `SwitchToTUI` reads the
  manifest to tell; a failure after the child was touched ends the launcher with
  that error. A STOPPED headless worker (its tmux session gone, or its agent
  exited) has no launcher to ask: `SwitchToTUI` continues it directly as a TUI
  (`continueLocked` with a mode override, or `respawnDeadAgent` for a dead pane),
  resuming the same conversation by the path Continue takes for a TUI worker, with
  no interrupt and no chained `continue`. That takes Continue's locks, the
  master's first (a running switch takes only the worker's own). The `mode: tui`
  is recorded with the relaunch, after the tmux session exists, so a row that
  reports the TUI has a session to attach to; the headless run's `actual_model`
  and `actual_reasoning_effort` are kept. A conversation that cannot be resumed
  (no saved resume ID) fails and leaves the worker stopped and headless. The
  result carries `continued: true`.
- **Hooks** are unchanged and still drive state, Worker Log narration (thinking
  text, which `--thinking-display summarized` keeps), actions, reports, health and
  `worker-attention`. The launcher drops `CLAUDECODE` and `CLAUDE_CODE_SIMPLE` from
  Claude's environment (no `--bare`), so hooks fire.
- **`qm read`** never captures an agent session's pane: it renders the worker feed,
  then Pi's recent lines or the latest activity. Plain terminals still capture.
- Old binaries rewrite `AgentManifest` without `mode`, so a `session-closed` hook
  run by a stale install turns a headless worker into a TUI on the next restart.

## Headless Pi workers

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
  command), `-- <prompt>` is appended so the TUI is not left idle. Pi's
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

## Codex app-server ownership

Every new or continued Codex process uses native messaging through a session-owned
app-server. Existing plain TUI processes keep tmux delivery until relaunched;
live reattachment does not replace their transport.

The pane runs `qm agent codex`, supervising one session-owned app-server. The
server inherits that session's environment and role configuration; it never starts
the shared Codex daemon. A TUI-mode launcher also supervises the foreground remote
TUI, and either process exiting, or the launcher receiving a termination signal,
stops the other. A headless launcher (below) has no TUI until a jump.
On resume, approval and sandbox overrides stay on the owning app-server; the
remote TUI rejects those overrides. Its model, effort and role overrides remain.
The private runtime carries `codex-native`, `cx.sock` (Codex's guarded alias to
an owner-only Unix socket), and a log capped at 1 MiB. Both the alias owner and
resolved socket's private parent/ownership are validated before connecting.
The supervisor locks the runtime directory from startup through shutdown. After
an unclean exit it removes a stale runtime socket entry only when the target is
missing or a validated socket refuses a connection. Codex owns the physical
socket behind an alias.
Session close/delete/prune owns runtime-directory removal.
Native sends rejoin only the recorded, already-loaded thread on that socket,
use `turn/start`, which atomically steers an active turn or starts an idle one
without a history query. Only an explicit refusal during manual compaction uses
`thread/queue/add` on that same owner; Codex consumes it after compaction. A missing
queue API is an error. They never answer server approval/input requests or cold-resume a missing
TUI. Once the marker exists, delivery errors do not fall back to tmux or retry an
uncertain RPC. The marker follows the transport on every relaunch, including a
dead-pane Continue; live reattachment preserves it. Restarting an exited Codex
agent with a legacy runtime allocates a private recorded runtime.

### Headless Codex workers

A Codex worker's pane runs `qm agent codex --headless [--resume <thread>] [--prompt
<text>] --config ... --` (`internal/codexnative/headless.go`, `questions.go`,
`conn.go`; `cmd/agent_codex.go`). The launcher keeps the supervision above but
starts no TUI and prints nothing to the pane. It is itself the one client of the
app-server (JSON-RPC over a websocket on `cx.sock`; wire shapes from openai/codex
rust-v0.172.0, `codex-rs/app-server-protocol`). Nothing after `--` is used: the
launcher builds the TUI's arguments only on a jump. **The app-server alone decides
the worker's lifetime**: the launcher exits when it exits, and never restarts it. A
connection the server drops is replaced: the launcher re-dials, initializes and
`thread/resume`s the thread (three attempts, 250 ms, 1 s and 3 s apart), and only a
server that stays unreachable, or a connection that drops more than 5 times in a
minute, ends the worker. What the old connection held is gone: the turn in flight is
unknown until the thread reports it, and the open questions are dropped, then asked
again by the server's replay to the new subscriber (the master hears each once more).
A headless launcher takes the runtime directory's lock with the waiting
`launcher.Lock`, so a Continue right after a stop waits for the old launcher to let
go; a TUI worker's supervisor keeps the immediate refusal. Logs go to
`codex-launcher.log` (1 MiB cap) beside `codex-server.log`.

- **Startup** runs in order: `initialize`
  (`experimentalApi`, an opt-out of the delta and progress notifications, no
  `requiredHumanApproval`), `initialized`, then `thread/resume` of `--resume`
  (`excludeTurns`) or `thread/start` (cwd only; approval, sandbox, model and
  effort come from the server's `-c` overrides), then `turn/start` with `--prompt`.
  A resume refused with "no rollout found" (a thread that never ran a turn) starts
  a new thread; any other refusal ends the launcher with its message. Frames are
  capped at 16 MiB. Control is served from the start, so a jump can arrive at any
  step (see the jump below).
- **Manifest.** The thread id goes to `agents[].resume_id` and `codex_thread_id`;
  the model and effort in the thread reply go to `actual_model` and
  `actual_reasoning_effort` (empty effort if Codex reports none). `mode` is set by
  Start like Claude's. Continue, restart and handoff keep it: headless relaunches
  with `--resume`, a TUI as a TUI.
- **Control socket** is the harness-neutral `ctl.sock` of the Claude section: `tui`
  and `answer`.
- **Server requests** arrive on the launcher's connection (Codex sends them to
  every connection subscribed to the thread). Command, file-change and permission
  approvals (and the legacy `applyPatchApproval`/`execCommandApproval`) are
  accepted for the session; workers run `approval_policy="never"`, so none is
  expected. `item/tool/requestUserInput` and `mcpServer/elicitation/request` are
  questions: reported to the master through the report path, held open (queue of 4,
  the rest refused with an empty answer or `cancel`), answered by a plain
  `questmaster send <worker> "<answer>"` exactly as in the Claude section
  (`launcher.MatchAnswers`). An elicitation offers `accept`, `decline` and `cancel`;
  a form can be answered with a JSON object of its fields. The `openai/userVerification`
  elicitation is cancelled at once (a device approval a launcher cannot give), and
  any other request method gets JSON-RPC `-32601`. `turn/completed` and a jump drop
  every open question, and `serverRequest/resolved` the one it names. The hook keeps
  a `request_user_input` worker `blocked`; the launcher's held-question marker
  (`launcher.Held`: Open when a question is queued, Reported once its report reached
  the master, Close on answer or resolution, Clear on turn end, jump and exit) is what
  keeps `worker-attention` from alerting about it too.
- **Failed turns.** A `turn/completed` with status `failed` writes one
  `The turn failed: <message>` status entry to the worker feed (credentials redacted),
  because the pane is empty and a usage limit or expired login would otherwise leave a
  silent worker. The launcher goes on: the app-server decides the lifetime.
- **Thinking.** A completed `reasoning` item's `summary` becomes one `thinking`
  feed entry (credentials redacted, capped), stored in the worker's `thinking.jsonl`
  as the Pi section describes; a master's is not recorded (`recordCodexThinking`).
  Raw reasoning content is never recorded, and `model_reasoning_summary` is left at
  Codex's default, so a model that returns no summary records none.
- **Jump to the TUI** (`qm tui <id>`, the `tui` mutation, `session.SwitchToTUI`):
  a jump during startup stops it before its next step (a call already sent
  finishes, so what Codex accepted is known); one that finds startup failed is
  refused, since the launcher is exiting and no TUI would follow. The launcher then `turn/interrupt`s the
  turn in flight (bounded at 6 s; it first waits for `turn/started` if Codex took
  the first prompt but has not said a turn began), records `mode: tui`, closes its
  connection so the TUI is the thread's only client, replies, and starts `codex
  --remote unix://<cx.sock> [resume <thread>] [-- <first prompt>]` in the same pane.
  **A jump never loses the assignment.** Codex reads the stored thread even to resume
  a loaded one, so the TUI resumes the thread only if it has a turn on record: it was
  resumed, Codex accepted the first prompt, or a turn started (also a thread not yet
  opened that `--resume` named). A thread with no turn is dropped from the manifest
  and the TUI starts its own. The first prompt is passed as the TUI's initial prompt
  whenever Codex was never given it, and never again once it was. The app-server
  keeps running throughout, so a message sent meanwhile starts or steers a turn the
  TUI then joins. Codex unloads a thread 60 s after its last subscriber leaves and
  the TUI cold-resumes it in that case. After the jump the launcher is the TUI-mode
  supervisor: either child exiting stops the other. Continue of a TUI worker
  respawns the TUI with `resume`.
- **Hooks** run in Codex's core on whichever client drives the thread, so they fire
  without a TUI and keep driving state, Worker Log commentary, actions, reports,
  health and `worker-attention`.
- **Tests** use `internal/codexnative/fakecodex`, a scripted app-server, and a
  `fakecodex` binary that `cmd`'s tmux integration test builds beside the real
  `qm`. They are evidence about the launcher, not about a live Codex. A test fails
  if production code imports `fakecodex`.

## Shared tmux theme

`internal/palette/palette.json` is the app/tmux colour source. Run
`go generate ./internal/palette` to emit Core's `Rendering/ThemePalette.swift`.
The generated `<state root>/tmux/theme.conf` uses `@questmaster_textBody`,
`@questmaster_line`, `@questmaster_color_blue` and the other semantic/named
colour options from the enforced file. `@questmaster_session_accent` is
session-local: `internal/sessiontheme` uses tracker colour precedence and worker
inheritance, sets it at launch, and refreshes live sessions after CLI/app
recolours and CLI/app config reloads. Writes are serialized under `theme.lock`
after metadata commits. Inventory is once per server; stopped sessions and
missing/default ownership are skipped. The same sync atomically replaces
`pi-accent` in each live Pi session's recorded runtime directory. The Pi extension
watches the directory and uses the file's effective colour (`#rrggbb`, or empty
if unset or explicitly cleared) for the input border, on launch and on live recolours.

Template v4 sources the theme. Existing user configs and status scripts are
never rewritten. To adopt it, add `source-file ~/.questmaster-state/tmux/theme.conf`
after the old visual settings (use the configured state root), then run
`qm tmux config reload`. Personal overrides go below that include. Prefix R
reloads the files and retains any session accent already set. CLI/app reloads
also remove the exact stock template-v3 border format copied onto older titled
panes, so those panes inherit the new theme; custom pane formats stay intact.
