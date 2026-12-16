# Jump to the TUI (headless Claude)

`qm worker tui <id>` and the serve mutation `tui` are both `session.SwitchToTUI`. It holds
the lifecycle lock and the delivery lock for the whole switch. The launcher forgets
its child's pid and stops Claude (an interrupt ends a turn in flight; a message queued
behind it would start its own turn, so the launcher interrupts again for each one until
Claude reports `idle`, bounded at 3 s; then stdin closes, then SIGTERM and SIGKILL,
each bounded). It records `mode: tui`, seeds the row (below), replies, and `exec`s the
TUI with the same flags in the same pane: `--resume <id>` once Claude has taken a turn,
`--resume <ResumeID>` for an earlier conversation, otherwise `--session-id <id>` (a
conversation that never started cannot be resumed), plus a first prompt when the TUI
has something to run.

- **First prompt** (`run.tuiPrompt`), in this order:
  1. **The launch prompt, when the conversation does not hold it.** `init` having been
     seen does not say the transcript has the assignment: Claude writes the first user
     turn only once it starts on it, and a jump about a second after a spawn lands
     first, leaving a `queue-operation` entry and an "[Request interrupted by user]"
     turn, so a TUI that resumes it has no task. `promptRecorded` looks in
     `$CLAUDE_CONFIG_DIR/projects/*/<id>.jsonl` (else `~/.claude`) for a `user` entry
     whose text equals the prompt, only in what was written since the launcher began
     (`transcriptMark`: a resumed conversation may hold the same words), bounded at
     32 MiB and 2 MiB a line. A transcript that cannot be found or read counts as
     not recorded: a repeated assignment costs less than a lost one. It then runs.
  2. **The carry-on prompt** (`carryOnPrompt`), when the stop cut a turn short (an error
     result that arrived while stopping: `run.interrupted`). It says the last turn was
     interrupted by a switch to an interactive terminal, to continue the task, and to
     answer any messages that arrived while it worked. Such a message is in the
     conversation as an interrupted user turn, which a resumed Claude does not act on by
     itself (`qm send` writes to Claude's own socket, so the launcher never holds the
     text and cannot pass it on). It is short and carries no Questmaster sender tag, so
     it does not read as a master's message.
  3. **Neither:** a worker that was idle at the jump opens as a TUI and waits.

  Pi's jump already ran: its queued messages go into the first prompt. Codex's TUI
  waits after an interrupted turn.
- **The row** never reads `stopped` during a jump. Claude's exit fires SessionEnd, which
  would mark it so, and the TUI's SessionStart is a moment away. So the launcher sets a
  switching flag in the manifest before it stops Claude (`state.MarkTUISwitching`, Pi's
  launcher too): the SessionEnd hook (Pi's `session_shutdown`) leaves the row alone while
  it is fresh (30 s, in case the launcher died mid-switch). Recording the mode clears it
  (so the TUI's own exit marks the worker stopped as usual) and the launcher seeds
  `starting` (`state.SeedAgentStartingAt`) right after.
- **A message that arrived meanwhile** waits and is delivered to the TUI over its socket:
  the switch keeps the delivery lock until the TUI's Claude session record and socket
  exist (`Runtime.InboxReady`, polled; bounded at 10 s). A timeout releases the lock and
  returns a warning (`inboxTimeoutWarning`) saying the TUI may be waiting on a dialog in
  its pane (Claude's workspace-trust prompt in a folder it has not trusted is the usual
  one; Questmaster does not answer it), and that message then takes the keystroke
  fallback, which is held while the pane is not at its prompt (`keystroke-send.md`).
  The timeout also marks the
  row `blocked` (`state.MarkTUIWaitingOnDialogAt`, `LastKind` `TUIDialogWait`, text
  `tuiDialogActivity`), but only when the TUI has fired no hook since the wait began
  (SessionStart only fires once any trust dialog is answered), so `worker-attention`
  alerts the master like any TUI block, with the worker's server and session target. The
  TUI's first SessionStart clears it: `suppressSpuriousStartingRegression` drops a
  `starting` for a blocked row, except for this mark.
- **A jump right after a spawn** finds no launcher socket yet, so `askLauncherToSwitch`
  retries the dial for up to 5 s (`defaultLauncherDialWait`) before "no launcher is
  listening", stopping early if the manifest already says TUI. A TUI returns to headless by a
  relaunch, not through its launcher (`references/headless-return.md`).
  If the reply is lost to the exec, `SwitchToTUI` reads the manifest to tell; a failure
  after the child was touched ends the launcher with that error.
- **A stopped worker** (its tmux session gone, or its agent exited), headless or already
  a TUI (`continuableAsTUI`: a TUI worker, never a master), has no launcher to ask:
  `SwitchToTUI` continues it directly as a TUI (`continueLocked` with a mode override, or
  `respawnDeadAgent` for a dead pane), resuming the same conversation by the path Continue
  takes for a TUI worker, with no interrupt, no chained `continue` and no carry-on prompt.
  That takes Continue's locks, the master's first (a running switch takes only the
  worker's own), and relaunches without the delivery lock: the relaunch takes the handoff
  lock exclusively, which comes before the delivery lock, so the delivery lock is taken
  once it returns and held until the TUI's inbox is open (a send in that instant takes the
  keystroke fallback). A worker found running once the locks are held is switched through
  its launcher like any other. The `mode: tui` is recorded with the relaunch, after the
  tmux session exists, so a row that reports the TUI has a session to attach to. A
  conversation that cannot be resumed (no saved resume ID) fails and leaves the worker
  stopped and headless. The result carries `continued: true`.
- **Bounds.** The jump runs under a 60 s bound (`jumpTimeout`) and the `tui` mutation under
  twice the usual mutation timeout (60 s): the launcher's stop takes up to about 14 s and
  the inbox wait up to 10 s.
