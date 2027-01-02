---
name: tmux-lifecycle
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). Rules for Questmaster's tmux routing, hook notifications, the worker guard and its grants (internal/guard), server inventory, manifests, runtime directories, headless worker launchers, the switch to a TUI and back to headless, and session close/delete/prune lifecycle in the Go backend (internal/tmux, tmuxroute, session, state, daemon, launcher, claudeheadless, piheadless, acpheadless, and the continue, delete, prune, tui, headless and tmux audit commands). Read before changing how sessions are created, found, closed, deleted or audited.
---

# Questmaster tmux routing and session lifecycle

The always-needed tmux rules (name the server and the exact session on every call, `tmux.SessionTarget`, the pane by its `NewSession` ID, TMUX variables stripped, the default server has no operational route) are in the root `AGENTS.md`. This file holds the detail behind them. When it and the live code disagree, trust the code. The worker guard (hooks, rules, grants) is in `references/worker-guard.md`: read it before changing `internal/guard` or the guard hooks. A master's blocking prompt, published and answered outside its terminal, is in `references/pending-prompt.md`: read it before changing `internal/pendingprompt`, its hook, the Pi extension's `ask_user` or `prompt.answer`. `Store.DiscoverSessions` decodes a manifest only when its file changed: read `references/manifest-cache.md` before changing it or `Manifest`. A compaction's overlay, its clearing rules and its feed entries are in `references/compaction.md`: read it before changing `cmd/hook_compact.go` or a harness's compaction hook. A sub-agent's `summon` and `dismiss` entries and where each harness says its task are in `references/subagent-tasks.md`: read it before changing `cmd/hook_subagent_task.go` or a harness's sub-agent hooks. The latest assistant message (hook state cap, row preview, the `last_message` request) is in `references/last-message.md`. A master's conversation (the user's words and the agent's final replies, `conversation.jsonl`, the `conversation` request) is in `references/conversation.md`: read it before changing what the hooks record or how it is classified. Pausing a session (`session.interrupt`: how each harness's running turn is stopped, what happens to queued messages, the refusals and bounds) is in `references/interrupt.md`: read it before changing `internal/interrupt` or a launcher's `interrupt` op. Claude's plan usage (the status line every Claude launch gets, `rate_limit_event`, `usage-limits.json`, the on-demand `usage.refresh`) is in `references/usage-limits.md`: read it before changing `internal/claudestatusline`, `internal/claudeusage` or `state.RecordUsage`. The Battle Report's own tmux session, the one session with no manifest (`battle-report-<label>`), is in `references/dashboard-shell.md`: read it before changing `dashboard.terminal`, `EnsureDashboardShell` or how sessions are counted for a restart.

- **Routing detail.** For targeted actions, missing ownership and explicit `default`
  are errors; aggregates treat them as stopped and omit them from route/handle
  discovery. Delete refuses them too; `questmaster session prune` removes one once
  stopped. Besides stripping the TMUX variables, `Server.Run` passes `-u`: a
  tmux client without a UTF-8 locale rewrites tabs in its output to `_`, which
  breaks every reader that splits on a tab (`RolePane` then reports no agent pane).
  `Server.Command` adds no `-u`, so attach keeps the user's terminal as it is;
  `tmuxtest` mirrors `Run`. Session panes receive their recorded label as
  `QUESTMASTER_TMUX_SERVER`; dev panes also receive `QUESTMASTER_TMUX_LABEL` for
  new CLI creations. Nothing assumes window or pane index 0, since a server may set
  base-index or pane-base-index. The caller's own pane counts only when TMUX names
  this server (`callerSession`).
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
  without the field gets a directory when Continue relaunches it
  (`Manifest.RecordedRuntimeDir` validates a recorded path and refuses an empty one).
- **Every agent launch goes to tmux as a short command that runs a private
  script**, `launch.sh` in the runtime dir (`stageLaunchCommand`): Start,
  Continue, the restart of an exited agent and handoff, masters and workers,
  TUI and headless. The launch command carries the whole system prompt with the
  instructions, and shell quoting can quadruple a text full of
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
  What one `qm session prune` run removes, and the daemon's automatic `session-prune` job: `references/prune.md`.
  The close handler rewrites its own manifest through `Store.Update` to signal
  the daemon's liveness watcher; runtime-directory removal alone is not watched.
  It removes the runtime directory only when no launcher holds its lock
  (`launcher.RemoveDirIfFree`; `references/prune.md`).
- **A worker's title is unique among its master's workers**, compared trimmed and
  case-insensitively against every worker in the master's `workers` list, running or
  stopped; a worker whose manifest is gone (deleted) does not count, and workers of
  other masters may share a title. `Store.CheckWorkerTitle` makes the check and
  returns `*state.WorkerTitleTakenError`, which names the existing worker's
  session ID. It runs under the master's lifecycle lock, the one lock that orders
  spawns: `Service.Start` checks before claiming an ID, and the socket `rename`
  mutation takes that lock around its check and manifest write (only for a
  worker; the pane write follows outside it). The first-prompt hook
  (`maybeDeriveTitle`) never writes a worker's title: a hook cannot wait on the
  lifecycle lock, and spawn already gives every worker an explicit locked title.
- The daemon's `status` reply (`qm daemon status`, Settings > Daemon) carries `started_unix`, the
  process's start, which an upgrade's re-exec keeps, and `pr_hosts`: per polled host the last good
  poll, the current error and the next try (`prstatus.Job.Health`). It starts no poll. The host
  results live in memory, so they start empty after a restart or an upgrade.
- The daemon's `dead-pane-reconcile` job marks the row of an agent whose pane is dead and whose
  process left no exit hook `stopped` (`PaneDied`). It skips a live switching flag, a session a pending
  handoff holds and a pane that died moments ago: `references/dead-pane-reconcile.md`.
- The daemon's `worker-attention` job inventories recorded servers once per pass
  and reads hook state for live, registered workers with a live owning master.
  Both sessions must use supported harnesses. With no eligible registered
  pair, it skips tmux and reports no work. An unavailable tmux command cannot
  keep an otherwise idle daemon alive.
  Hook state holds one `blocked_since` token and `blocked_alerted` acknowledgement
  per episode, so pending alerts survive a daemon restart. Messages wait while the
  master is busy. Each transport rechecks the pending episode at submission.
  Subagents temporarily waking a blocked parent preserve its unanswered episode.
  The job also alerts once when a worker stays `working` for 30 minutes without
  reported activity, ends a turn without reporting on its master's latest
  instructions, or dies: `references/worker-attention.md`.
  A held delivery defers further sends to that master until the next pass.
  A pass resumes after its last visited row when its budget expires, so slow sends
  cannot indefinitely starve later masters. Delivered episodes awaiting their
  state acknowledgement are retained only for registered live workers and retry
  the acknowledgement without resending. These daemon acknowledgements poll a
  nonblocking flock; cancelled attempts retain no background lock waiters.
  Blocked alerts include the worker's recorded server and exact session target
  for manual inspection of a native dialog; they do not answer the dialog.
- **The user's default server has no operational route.** `ProbeDefaultSessions`
  is the one remaining reader, used by audit and
  cleanup guards to detect managed sessions that remain there. It runs only `list-sessions` through
  an explicit socket path computed from `TMUX_TMPDIR` (or `/tmp`) and the uid;
  default is never a router handle or part of operational lifecycle/messaging
  inventory. Cleanup only preserves or refuses its sessions; it cannot mutate them.
  A missing socket is empty; a failed probe makes the audit gate unknown.

## CLI command names

The CLI tree is `send` plus the nouns `session`, `worker`, `quest`, `artifact`, `pr`, `guard`, `instructions`, `agent`,
`project`, `hooks`, `skills`, `daemon`, `tmux` and `version`: every list verb is `ls` (alias `list`) and every master
selector is `--master <id>`. Installed hook scripts, launchers, tmux hooks and the app call hidden commands by name, so
those names are frozen: `hook`, `guard check`, `agent claude|codex|pi|acp|statusline`, `tmux session-closed`, `daemon run|check-upgrade`
and the `daemon` subcommands the app runs. A renamed command is a plain unknown-command error: no aliases, no pointers.

## Session handoff

`questmaster session handoff --notes-file` stages a master and its live workers under their existing session IDs. A daemon job waits for idle turn boundaries and rechecks membership and exact panes before replacing the master, then each worker. It keeps the old native resume IDs for recovery. A staged note for a stopped worker is used by the next Continue that launches that worker. Either Continue path (slow path or a dead-pane respawn, `qm worker tui` included) records the relaunch as any Continue does (mode, agent path, `last_resumed_at`, agent exit) but keeps the resume IDs `markHandoffLaunch` cleared. The note counts as submitted only once the pane was launched with it: `recordResume` writes the manifest extra `handoff_note_submitted` (the note's launch ID), and `continueHandoffNote` tests that, not `agent_launch_id`, so a Continue that failed after marking the launch ID leaves the note for the next one. `--workers` hands off only the named workers and leaves the master and the others running: `references/handoff-workers.md`.

The durable record under `handoffs/` holds sends while pending, for the whole group or only a worker-only handoff's members. The group handoff lock excludes a cutover from hook writes and message submission. Lifecycle operations take the master and then the worker lock before the handoff lock. A distinct launch ID in the manifest and in the pane environment rejects hooks from the previous process. The daemon waits for the outgoing pane process to exit before starting the replacement, then checks the first-turn hook and the new native ID. The session manifest, worker registry, PR watches, artifact links and Worker Log retain their Questmaster IDs across the pane process replacement.

A handoff pass's cut-short, deadline, quiet and size rules are in `references/handoff-pass.md`: read it before changing `HandoffJob` or `handoffQuiet`.

## Headless Claude workers

A Claude worker's pane runs `qm agent claude` (hidden; `internal/claudeheadless`),
which supervises `claude -p --input-format stream-json --output-format stream-json
--verbose --thinking adaptive --thinking-display summarized
--disallowedTools AskUserQuestion --permission-prompt-tool stdio` plus the TUI's permission, settings, effort,
model, system-prompt and name flags. It prints
nothing to the pane and holds Claude's stdin open (Claude exits when it closes);
stderr goes to a 1 MiB log in the runtime dir. tmux still owns the process, so
close, delete, prune and audit are unchanged. Masters stay TUIs. A harness opts in
with `Runtime.Headless` (Claude, Codex, Pi and ACP agents do; Codex's launcher is under "Codex
app-server ownership", Pi's in `references/headless-pi.md`, ACP's in `references/headless-acp.md`);
`internal/launcher` is the harness-neutral half the next harnesses reuse.

The launcher holds an exclusive lock on its runtime directory for its whole life
(`launcher.Lock`, as the Codex supervisor does), so two launchers never run for one
session. A launcher waits up to 15 s for one that is still stopping its Claude (a
Continue right after a close), then gives up; either way it never removes the
other's socket or pid file (`Server.Close` unlinks only the socket file it bound, by inode), and it opens (and truncates) the log only once it holds
the lock. It
chooses the conversation ID itself and starts Claude with `--session-id <uuid>`,
because Claude names the conversation only when the first turn arrives; a jump
before that still resumes the right one. On SIGTERM or SIGHUP (closing the tmux
session) it stops Claude the way a jump does, interrupt first, so a busy turn and
its tools stop promptly: stdin EOF alone does not stop a running turn. A stopping
launcher lets go of the runtime directory within about 13.5 s (1.5 s interrupt, 3 s
drain, 5 s close, two 2 s kills), which the 15 s wait covers. `Start`
refuses a headless worker whose `ctl.sock` path would pass the 103-byte limit.

- **System prompt and instructions.** A launcher's session flags (after `--`) are the
  TUI's from the same `BuildCmd`: the role's prompt, the instructions block (the role's own slots,
  always present), the class voice and the parent brief are one `--append-system-prompt` value
  (Claude, Pi), or Codex's `developer_instructions` on the app-server's `-c`, which `thread/start` and
  `thread/resume` never override. The launcher gives them to the headless harness and
  again to the TUI a jump execs, so every launch kind (spawn, Continue, restart, handoff,
  the jump of a stopped worker) reads the instructions exactly as a TUI worker
  does. Storage, prompt order and the wire: `references/instructions.md`. Masters, and so the class voice, are never headless.
- **Worktree for a worker.** `questmaster worker spawn --worktree <branch>` makes the git worktree a worker
  starts in (`internal/worktree`, called from `Start` through `StartOpts.PrepareCwd`) and undoes it when the spawn
  fails before the agent has started. Read `references/spawn-worktree.md` before changing it.
- **Claude in Chrome.** `questmaster worker spawn --chrome` (`SpawnOpts.Chrome`) records `agents[].chrome` and
  adds `--chrome` to Claude's session flags, so the headless `claude -p` (which ignores
  `claudeInChromeDefaultEnabled`) lists the `mcp__claude-in-chrome__*` tools and the TUI a jump execs
  keeps them. Continue, restart, handoff and both mode switches rebuild from the manifest (`buildSavedLaunch`),
  so they keep it; without the flag no `--chrome` is passed. Only a harness whose `agent.Spec` declares `Chrome`
  (Claude) takes it: `Start` refuses another with `agent.ValidateChrome`. Spawn flag only, not on the serve socket.
- **Mode** is `agents[].mode`, `headless` or `tui`; empty means `tui`
  (`Manifest.AgentMode`; `RecordedAgentMode` is the raw value). Start sets `headless` for a
  worker whose harness opts in.
  Continue, restart and handoff keep it: headless resumes with `-p --resume`, a TUI
  as a TUI; a worker with no mode restarts as a TUI and the relaunch records `tui`
  (the idle-return job skips it until then). A jump changes it to `tui`, and a TUI worker returns to `headless` by hand
  (`qm worker headless`) or when the daemon finds it idle (see "Return to headless"). Each
  switch is a `mode` feed entry. `actual_model` and `actual_reasoning_effort` are the launcher's
  record from `system/init` (the model Claude reports; init reports no effort, so
  the `--effort` flag it was started with stands in). Every relaunch (Continue,
  restart, handoff, the jump) keeps them (`buildSavedLaunch`) until a new init
  overwrites them, since it asks for the same requested model and effort and a
  worker that has taken no turn would otherwise read as having none; a TUI worker's
  row still shows what its headless run reported. The row carries `mode`, `model`,
  `reasoning_effort`, `requested_model` and `requested_reasoning_effort` (additive,
  no protocol bump), and so do `questmaster session status <id>` (top level) and each entry
  of `questmaster worker ls` (`state.AgentRuntime`, from `Manifest.AgentRuntime`; each
  key is omitted when unknown).
- **Control socket** `ctl.sock` in the runtime dir (0600, path at most 103 bytes);
  `{"op":"interrupt"}` pauses the turn (`references/interrupt.md`):
  one newline-terminated JSON request per connection (up to 1 MiB, 5 s to send; an ACP launcher
  also takes `{"op":"message"}`).
  `{"op":"tui"}` replies `{"ok":true,"mode":"tui"}`; `{"op":"answer","text":"..."}`
  (text at most 32 KiB) replies `{"ok":true,"answered":true|false}`; a refusal is
  `{"ok":false,"error":"..."}`. The reply is flushed before the launcher's
  follow-up runs. `Server.Serve` retries a temporary accept error (descriptor
  exhaustion, an aborted connection, a timeout) with a wait doubling from 5 ms to
  1 s, and returns on a closed listener, a cancelled context or any other error.
  The launcher also writes `launcher-child.pid`, which the Claude
  messaging socket lookup uses because the pane's own process is the launcher. A
  session record must still name the pane, and a headless send never falls back
  to tmux keystrokes. A launcher opens its inbox moments after its spawn or a
  Continue, so a send to a headless Claude or Pi worker waits for
  `Runtime.InboxReady` first (`Runtime.Send`, `waitForHeadlessInbox`, polled every
  100 ms, bounded at `DefaultHeadlessInboxWait` = 5 s, under the delivery lock). Past
  the bound the send fails with "headless Claude/Pi is not accepting messages" and
  the cause, never a tmux-keystroke error. A TUI-mode worker is not waited for.
  A launcher that has exited has nothing to wait for: the send fails at once with
  `agent.ErrWorkerNotRunning`, and the waits resolve the pane once. Read
  `references/headless-send.md` before changing `waitForHeadlessInbox` or `awaitInbox`.
- **Permission requests, no questions.** `--permission-prompt-tool stdio` makes
  Claude send a `can_use_tool` `control_request` before a tool that needs a person.
  The launcher allows every one at once (a bare allow runs the tool as asked; the
  worker runs `bypassPermissions` anyway). The same mode would also load
  `AskUserQuestion`, which plain `-p` leaves out, so `--disallowedTools
  AskUserQuestion` keeps the tool from being offered (checked against claude
  2.1.334: the `system/init` tool list lacks it). A worker asks its master with
  `questmaster send master`, never an ask-user tool, and nobody reads a dialog in an
  empty pane, so a headless Claude launcher holds no question, reports none, and
  takes no `answer` op. A TUI Claude (a master, or a worker after a jump) has the
  tool as usual and the hooks keep its row `blocked` while it waits.
- **Held-question marker** (`internal/launcher/held.go`, harness-neutral). Pi's, Codex's and
  the ACP launchers route every question through `launcher.Held`: `Open` when it holds one,
  `Reported` only after its report to the master returned no error, `Close` on
  answer, cancel or expiry, `Clear` when the turn ends or before the launcher stops
  its harness, execs the TUI or exits. While a question is both open and reported,
  `question-held` (the launcher's PID) is in the runtime dir.
  `workeralert.headlessQuestion` withholds the blocked alert only for a headless
  worker whose `launcher.QuestionHeld(dir)` is true; a dead PID's marker is
  ignored and `NewHeld` removes a predecessor's. Any other block alerts as usual:
  a question whose report failed, an ask tool that bypasses the dialog path, an
  error. A new harness's launcher that holds questions must use `Held` and add its
  own test.
- **Answering** is a plain `questmaster send <worker> "<answer>"`: for a headless
  worker whose launcher holds questions (`Runtime.HoldsQuestions`: Pi, Codex and ACP agents, not
  Claude) `Runtime.Send` offers the message (sender tag stripped) to the launcher's
  `answer` op first. With a question open it is the answer, delivery is
  `accepted`, and no turn starts; with none open it is an ordinary message. Only
  the worker's own master (a send or a broadcast tagged `[MASTER:<parent>]`) and
  the user (no sender, `[FROM:external]`) can answer; any other sender, such as
  another worker, a peer master or an alert, is an ordinary message and the
  question stays open. A send from inside any session, a Questmaster shell tab included,
  is tagged with that session's id (`[FROM:qm-...]`) and is not the user's; a master's
  broadcast (`send all`) is the master's send. One
  question: the whole message is the answer. Several: one non-empty line per
  question in order, otherwise the send fails naming the count and the question
  stays open. An option label (any case) wins over a 1-based option number; other
  text passes through as free text. Multi-select is comma-separated, each part
  matched, joined with `, `; a multi-select answer that names nothing is refused.
  `launcher.Question` and `launcher.MatchAnswers` are
  harness-neutral: Pi's dialogs and Codex's requests use them. A question that
  ended while its answer was being written (Pi timed the dialog out, the run was
  stopping) has nothing to take the answer, so the reply is `answered: false` and
  the text is delivered as an ordinary message.
- **Delivery lock** (`Store.WithDeliveryLock`, `<id>.delivery.lock`, removed
  only with its session, `references/prune.md`) serializes one worker's deliveries against its switch to the TUI. It is
  the innermost lock: after the handoff lock (shared for deliveries) and the
  lifecycle lock. `message` takes it around every send and re-reads the manifest
  once it holds it, so a message that waited out a switch sees the mode the switch
  left. Keystroke sends to a Claude TUI: `references/keystroke-send.md`.
- **Jump to the TUI** (`qm worker tui <id>`, serve mutation `tui`, both `session.SwitchToTUI`)
  refuses a harness with no terminal UI (`Spec.HeadlessOnly`) and
  holds the lifecycle lock and the delivery lock for the whole switch: the launcher
  interrupts the turn in flight and the turns queued behind it, stops Claude, records
  `mode: tui`, seeds the row `starting` (a switching flag in the manifest keeps Claude's
  exit hook from marking it `stopped`), and `exec`s the TUI in the same pane. **The TUI never opens idle on work it was cut off from.** It
  gets a first prompt when the conversation's transcript does not hold the assignment (a
  jump right after a spawn: `init` is seen before Claude writes the first user turn), and
  otherwise, when the jump cut a turn short, a short carry-on prompt (no sender tag) that
  tells it to continue the task and answer the messages that arrived meanwhile, which sit
  in its history as interrupted user turns. A worker idle at the jump opens and waits. A
  jump holds the delivery lock until the TUI's inbox opens; past 10 s it warns and marks
  the row `blocked` (a dialog such as workspace trust is probably up), which alerts the
  master, and the TUI's first SessionStart clears it. A stopped worker is continued
  directly as a TUI, with no interrupt and no carry-on. The rules, the transcript check
  and the locks are in `references/headless-claude-jump.md`: read it before changing
  `SwitchToTUI`, `tuiArgs` or `waitForTUIInbox`.
- **Return to headless** (`qm worker headless <id>`, which is
  `session.SwitchToHeadless`; and the daemon's `tui-idle-return` job). The TUI worker is
  stopped and the same conversation resumes under the headless launcher in its pane, with
  the model and effort the TUI last ran with, under the lifecycle and then the delivery lock
  the jump takes, held until the launcher's inbox opens. The daemon switches a worker only
  after it has had no tmux client attached, an idle or done state and nothing left running or
  scheduled for 3 minutes (`session.IdleReturnGrace`), and any switch is refused for a master, a headless or
  stopped worker, a working, blocked or starting TUI, and a screen that shows a dialog or
  typed text. Read `references/headless-return.md` before changing `returnToHeadless`,
  `tuiscreen.Refusal` or `IdleReturnJob`.
- **Turn ends** (interrupt, API error, background work left running, notification types, the
  version gate on Claude's `Interrupt` hook): read `references/turn-end.md` before changing them.
- **Hooks** are unchanged and still drive state, Worker Log thinking (the transcript's
  thinking text, which `--thinking-display summarized` keeps, goes to `thinking.jsonl`:
  see `references/headless-pi.md`), actions, reports, health and `worker-attention`. The
  launcher drops `CLAUDECODE` and `CLAUDE_CODE_SIMPLE` from Claude's environment
  (no `--bare`), so hooks fire.
- **Events the launcher reads** (the `result` line, `system/init`, `can_use_tool`,
  `session_state_changed`, and how they are told apart) are in
  `references/headless-claude-events.md`: read it before changing `internal/claudeheadless`.
- **Failed turns and exits** (`cmd/agent_failure.go`, all three headless harnesses).
  The pane is empty and a failed turn fires no `Stop` hook, so the launcher records it
  (a TUI's `StopFailure` hook does so there; see `references/turn-end.md`). A Claude result with `is_error` (an expired
  login, a usage limit, an API error), unless the launcher itself is interrupting
  Claude, leaves the row `blocked` with `Error: <text>` as its activity and adds an
  `Error: <text>` `message` entry to the feed (the `status` kind keeps only
  working, done and blocked text, so free text must be a message), credentials
  redacted. A launcher that ends with an error (Claude or Pi exited by itself, a
  failed start) leaves the row `stopped` with the error and the same feed entry. A
  launcher whose launch the manifest no longer names writes nothing, and a newer hook
  event is not overwritten. The blocked alert for a headless worker names no dialog
  and no pane, only `qm session read`. Pi's own extension already records its failed turns.
  A launcher stopped by a signal while a turn runs (its pane was closed) adds
  "Stopped: the worker's pane closed mid-turn" to the feed
  (`recordClosedMidTurn`, `Options.ClosedMidTurn` of all three launchers; Claude's
  `running` state, Pi's `get_state`, Codex's active turn; the row is `stopped` by
  the hook already). An idle worker's close is the ordinary end of a session and
  gets no entry, because nothing was lost and the row already says why.
- **A failed turn survives a Continue of a live launcher.** The failed turn leaves
  the row `blocked` and the launcher running, so Continue finds a live pane and
  starts nothing; `reattach` calls `clearHeadlessFailure`, which resets a `blocked`
  headless row to a fresh `starting` (`state.ResetBlockedAgent`; it folds to idle).
  A question the launcher holds (`launcher.QuestionHeld`) and a TUI row are left.
- **`qm session read`** never captures an agent session's pane: it renders the worker feed,
  then Pi's recent lines or the latest activity (thinking included unless `--no-thinking`),
  and a stopped worker reads too (the feed is on disk). Plain terminals still capture, and
  need to be running.
- Old binaries rewrite `AgentManifest` without `mode`, so a `session-closed` hook
  run by a stale install turns a headless worker into a TUI on the next restart.

## Headless Pi workers

A Pi worker's pane runs `qm agent pi` (hidden; `internal/piheadless`), which
supervises `pi --mode rpc` with the TUI's flags. Mode, `ctl.sock`, `qm worker tui`, the
answer path and the empty pane are the Claude workers' (above). What differs (the
conversation id, messaging through the extension's `pi.sock`, dialogs as questions,
the jump's `clear_queue` and `abort`, the queued text and the extension's `pi-queued.json` card list it carries to the TUI, hooks
and the TUI inbox wait) is in `references/headless-pi.md`: read it before changing
`internal/piheadless`.

## Headless ACP workers

An ACP agent's worker (Antigravity) runs `qm agent acp` (hidden; `internal/acpheadless`).
It is worker-only and always headless. Its private home, startup and resume, mid-turn
messages, permissions, questions and stop order are in `references/headless-acp.md`: read
it before changing `internal/acp`, `internal/acpheadless` or an agent's ACP profile.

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
socket behind an alias. A dead launcher's app-server is reclaimed by exact PID; read `references/codex-app-server.md` before changing it.
Session close/delete/prune owns runtime-directory removal.
Native sends rejoin only the recorded, already-loaded thread on that socket,
use `turn/start`, which atomically steers an active turn or starts an idle one
without a history query. Only an explicit refusal during manual compaction uses
`thread/queue/add` on that same owner; Codex consumes it after compaction. A missing
queue API is an error. They never answer server approval/input requests or cold-resume a missing
TUI. Once the marker exists, delivery errors do not fall back to tmux or retry an
uncertain RPC. The marker follows the transport on every relaunch, including a
dead-pane Continue; live reattachment preserves it. Restarting an exited Codex
agent whose manifest records no runtime directory allocates a private one.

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
- **No `request_user_input`.** A headless worker's app-server runs with
  `-c tools.experimental_request_user_input.enabled=false` (`agent.codexNoUserInputTool`;
  the setting in codex-rs `core` config, rust-v0.172.0, which also gates
  `request_user_input_async`, and which the installed 0.172.0 accepts while an older
  Codex ignores an unknown key), so the model is not offered the tool, as Claude's
  worker is not offered `AskUserQuestion`. In Default mode the tool is unavailable
  anyway unless the under-development `default_mode_request_user_input` feature is on.
  A TUI-mode launch keeps the tool, and the app-server keeps the setting after a jump.
  The `item/tool/requestUserInput` handler stays as a safety net: no live Codex turn
  has confirmed the tool is gone, and MCP elicitation uses the same machinery.
- **Failed turns.** A `turn/completed` with status `failed` records the turn as
  Claude's failures are (`recordWorkerFailure`): the row goes `blocked` and the worker
  feed gets one `Error: The turn failed: <message>` message (credentials redacted),
  because the pane is empty and a usage limit or expired login would otherwise leave a
  silent worker. The launcher goes on: the app-server decides the lifetime. A
  launcher that exits with an error leaves the row `stopped`, as Claude's does.
- **Thinking.** A completed `reasoning` item's summary becomes one `thinking` feed entry and
  sets the plate (`state.NoteThinking`). A master's is not recorded, and raw reasoning content
  never is. The setting, delta opt-in and writer are in `references/headless-codex-thinking.md`.
  Fixture-tested only; Codex cannot run live here until about 2027-01-01.
- **Jump to the TUI** (`qm worker tui <id>`, the `tui` mutation, `session.SwitchToTUI`):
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

The app/tmux colour source, the generated `theme.conf`, the per-session accent (`@questmaster_session_accent`,
`pi-accent`) and the template v4 adoption steps: `references/tmux-theme.md`.
