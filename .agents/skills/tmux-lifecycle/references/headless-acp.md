# Headless ACP workers

A worker of an agent that speaks the Agent Client Protocol (ACP, JSON-RPC over
stdio; today Antigravity, `agy acp`) runs `qm agent acp <agent>` (hidden;
`internal/acpheadless`) in its pane. The launcher is the agent's only client
(`internal/acp`), the pane stays empty, and the runtime dir holds `ctl.sock` and a
1 MiB `acp-headless.log`.

## Adding an ACP agent

Shared code knows an ACP agent only through its `agent.Spec`:

- `ACP` (`*acp.Profile`): `Args`, `Prepare` (private configuration before a
  launch), `SessionMeta` (carries the system prompt) and `Tool` (its tool calls in
  Pi's words). The profile lives in its own package (`internal/antigravity`).
- `Runtime: acpRuntime(name)`, `Models: {Native: ModelListACP}` and
  `Efforts: EffortSourceACP`.
- `WorkerOnly`: `Start` refuses it as a master, and `agent_availability` marks its
  entry `worker_only`. `HeadlessOnly`: it has no terminal
  UI, so `qm worker tui` and the `tui` mutation refuse, Continue stays headless and
  `tui-idle-return` skips it.

The guard's harness constant and payload parser are the other places that name one.

## The launch

- **Private home.** `<state root>/<session id>/acp`, not the runtime dir, which
  closing a session removes: Continue resumes from it. Delete and prune remove it
  with the session's state dir.
- **Startup**: `initialize` (no filesystem or terminal capabilities; form
  elicitation), then `session/new`, or `session/resume` on a Continue. Resume
  replays no history (`session/load` would repeat the feed). A refused resume ends
  the launch: it never starts a new conversation over a lost one. The conversation
  id goes to `agents[].resume_id` and the Spec's `ResumeKey`; the model, then the
  thought level, are set with `session/set_config_option`.
- **Models and thought levels** are the session's `configOptions` (categories
  `model`, `thought_level`). A listing (`acp.List`, `modelsuggest/acp.go`) opens a
  session with an empty home and cwd, no MCP servers and no `Prepare`, and sends no
  prompt.

## While it runs

- **Messages** arrive as the `message` op on `ctl.sock` (`launcher.SendMessage`,
  delivery `accepted`; one request is at most 1 MiB) and go at once as a
  `session/prompt`, also mid-turn: agy folds it into the running turn and answers
  the earlier prompt with `end_turn`, so a turn ends only when no prompt is left
  unanswered. At most 64 messages and 4 MiB wait while the session starts. A send
  never falls back to keystrokes.
- **Activity** is `session/update` translated into the Pi hook actions (`say`,
  `thinking`, `tool_execution_*`, `subagent_*`, `agent_settled`), run in the
  launcher's process. There are no new feed kinds and the agent's own hooks report
  nothing. Not reported by agy: compaction (only `usage_update`, which gives the
  context) and a sub-agent's end (dismissed when the turn ends).
- **Permissions**: every `session/request_permission` is answered `allow_once`. A
  rejection would end the turn, and a skip-permissions mode hid sub-agent calls.
  Refusals are the guard's.
- **Questions**: an `elicitation/create` form is held (`launcher.Held`; up to 4
  open, 8 fields), reported to the master and answered by a plain send, as Pi's
  dialogs are (`headless-pi.md`).
- **Pause** sends `session/cancel` (`interrupt.md`).
- **Stop**: cancel questions and the turn, close stdin, then SIGTERM, and SIGKILL
  last. agy runs a command in its own process group, which a SIGKILL of agy
  orphans.

## Antigravity

`--gemini_dir=<home>` holds its configuration and conversations, so the user's
`~/.gemini` supplies none. It does not move agy's scratch sandbox profiles: a live
run left an empty `~/.gemini/sandbox/profiles` behind. Sign-in comes from the
keychain. The system prompt is `_meta.antigravity.systemPrompt.append` (a
`--agent` definition without `tools` lost the shell). `Prepare` writes the one
hook, the guard (`worker-guard.md`). agy 1.6.7.

## Tests

`cmd/testdata/fakeacp` is the scripted agent for the package tests and `cmd`'s
tmux integration test. No test runs `agy`.
