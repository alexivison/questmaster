# Return to headless (a TUI worker)

A worker that jumped to its TUI (`references/headless-claude-jump.md`) goes back to its headless
launcher by `questmaster worker headless <id>` (`session.SwitchToHeadless`) or by the daemon's `tui-idle-return` job
(`session.IdleReturnJob`). Both are `Service.returnToHeadless`. Claude, Pi and Codex share it; the
harness-specific parts are the screen layout (`internal/tuiscreen/screen.go`) and the
conversation's record of its model and effort (`agent.Runtime.ConversationRuntime`).

## The switch

It takes the worker's lifecycle lock and then its delivery lock, the order a jump takes, and holds
both until the launcher's inbox is open (`waitForInbox`, bounded at 10 s, a timeout only logs:
`Runtime.Send` waits for a headless inbox itself). A jump racing it waits on the lifecycle lock
and then finds the mode the other left. The switch takes only the worker's own lifecycle lock, as
a running jump does, and never the handoff lock: a new launch ID needs the exclusive handoff lock, which
comes before the delivery lock, so the switch keeps the session's launch ID
(`prepareRespawn(..., rotateLaunch=false)`).

Refusals (`session.ErrReturnRefused`, each with its reason): a master or plain terminal; a worker
that is already headless; a harness with no headless mode or with no terminal UI (`Spec.HeadlessOnly`, which the daemon job skips); a pending handoff that holds the worker or a staged handoff
note; a stopped worker (Continue resumes it as a TUI); a state that is not `idle` or `done` (a
`starting` row that has been quiet for 15 s counts as idle, as the tracker folds it, so a TUI that
has been up that long qualifies); a screen that is not an empty input box; and a launch that cannot
start (step 4: binary missing, harness disabled, working directory gone), checked before the TUI is stopped.

1. **Screen check** (`tuiscreen.Refusal`, a `capture-pane -p -e` of the visible screen): Claude's
   input box is one `❯` line between the last two full-width `─` rules (Claude puts the session's name in the upper one, which a rule may carry), Pi's is the empty editor
   between them, Codex's is the last `›` composer line with a footer under it. Dim text is a
   placeholder or a suggestion and counts as empty; normal-intensity text is typed text. A screen
   with no such box (a permission dialog, a `/model` picker, an extension select), more than a status
   line under the box, a numbered-choice marker, or a dialog hint ("esc to cancel", "do you want
   to") is refused. The claude and pi layouts were taken from live panes; Codex's from its source and
   one idle pane, and no live Codex session has confirmed its dialogs.
2. **Conversation id**: `recoverResumeID`, then the manifest's saved id; none refuses.
3. **Model and effort** (`withConversationRuntime`): the harness's own record says what the TUI last
   ran with, which a `/model` or `/effort` typed there changes and nothing else reports: Claude's
   transcript (the newest non-sidechain assistant `message.model`; the effort from the newest
   `/effort` or `/model` output), Pi's session file (`model_change` and `thinking_level_change`),
   Codex's rollout (`turn_context`). A value that differs from what the headless run last reported
   (`actual_model`, `actual_reasoning_effort`) replaces the launch request in the manifest, and so
   in the relaunch and in every later Continue; an effort the harness lists as unsupported for the
   model is dropped. What the record does not say stays as it was.
4. **Prepare the launch** (`prepareRespawn`), while the TUI is still alive: the saved launch
   (`buildSavedLaunch`: binary not found, harness disabled in Settings), the resume-id check, the working
   directory (`savedCwd`), the harness's launch assets and a private runtime dir for a legacy manifest. A
   failure is a refusal (`ErrReturnRefused`, so the daemon job treats it like any other) and nothing
   has touched the pane: the TUI keeps running.
5. **Stop the TUI** (`relaunchHeadless`): the switching flag (`state.MarkTUISwitching`) keeps the
   TUI's exit hook from marking the row `stopped`; remain-on-exit, an inert `exit 0` respawn, then a
   wait for the old pane process to exit (killed by PID after 5 s). The flag is left to expire (30 s)
   rather than cleared, since the old process's hook may run after the respawn.
6. **Launch** (`commitRespawn`) with mode `headless`: the saved launch resumes the
   conversation with the same prompt, instructions, model and effort flags, and records the mode.
7. **Record**: the row is seeded `starting`, and a `mode` feed entry is written.

A failure after the TUI has stopped (steps 5 and 6) leaves the manifest at `tui` with a dead pane, which
Continue resumes as a TUI. The row would read `idle`, since the switching flag kept the TUI's exit hook
from stopping it, so `relaunchHeadless` marks it `stopped` with the error as its activity
(`state.MarkAgentStoppedAt`, last kind `RelaunchFailed`) and adds an `Error: ...` message to the feed.

## The daemon job

`tui-idle-return` runs under `jobs.lock` and looks every 5 s. A worker is switched only when its
manifest *records* `mode: tui` (`Manifest.RecordedAgentMode`, not `AgentMode`, which reads no mode as
`tui`), it is a worker of a harness with a headless mode, on a live recorded server, and all of these have
held for `session.IdleReturnGrace` (3 minutes) without a break: no tmux client is attached to its
session (`tmux.Client.AttachedClients`, one `list-clients` per server per pass; an unreadable
server counts as someone attached), its state is idle or done, and no sub-agent, background task or
scheduled wakeup is left, which a relaunch would end (`workAfterTurn`, `references/turn-end.md`; only the
job checks this, not `worker headless`). The clock is the job's own
(`quietSince`): a restart starts every grace over, which only delays a switch. The switch rechecks the
attached clients and the work left under the locks. A worker the switch refuses (a dialog or typed text on its
screen) or fails to switch starts its grace over, so it is tried again no sooner than 3 minutes
later. One worker is switched per pass.

**A worker launched before modes existed stays a TUI.** Its manifest records no mode, so it is a TUI
nobody chose to make headless, and the job (`returnCandidate`) leaves it alone: after an upgrade the
daemon does not relaunch every idle old worker as a burst of conversation resumes. A relaunch of the
worker, a Continue or the restart of an exited agent, starts it as a TUI as before and now records
`mode: tui` (`buildSavedLaunch`; only a worker of a harness with a headless mode), which makes it a
worker the job may return. `questmaster worker headless <id>` still works on one: the user asked for it, and the
same checks apply (quiet state, an empty input box).

## Mode entries

`workerfeed.KindMode` (`"mode"`): text `tui` or `headless`, an optional `reason`:
`jump` (`SwitchToTUI`, also a stopped headless worker continued straight into a TUI), `manual`
(`questmaster worker headless`) or `idle` (the daemon). It is written once per switch, after the mode has
changed, to the session's state log like any chat entry (`workerfeed.RecordModeEntryAt`; the hook
event field is `chat_reason`). `qm worker log --text` and `qm session read` print "[Mode] Switched to TUI (jump)" and
"[Mode] Returned to headless (idle)"; a Pi worker's `qm session read` returns Pi's own recent lines, which carry
no switches, so the newest five mode entries follow them (`message.recentSideEntries`, which adds thinking entries). It is additive: no protocol bump, and a decoder that does not
know the kind drops it.

## Continue seeds the row

A Continue that starts an agent process (the slow path, and the restart of an exited agent in a live pane) seeds
the agent's row `starting` first (`seedStarting`, which is `state.SeedAgentStartingAt`): a stop with no exit hook
(reboot, tmux crash, SIGKILL) leaves the row `working` or `blocked`, and the resumed agent's own start hook is
dropped for such a row (`suppressSpuriousStartingRegression`). A reattach to a live agent and a shell seed nothing;
a seed failure is logged and does not fail the Continue.
