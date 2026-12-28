# Latest assistant message

`PaneState.LastMessage` and `LastMessageAt` hold an agent's latest `say` or final `message` text, set in
`addChatEntryAt` (`cmd/hook.go`) for Claude, Codex and Pi alike. Thinking, tools and errors never set it (a Pi
`agent_settled` error restores the previous value); thinking has its own field, below. The text is redacted, keeps its line breaks as `\n`, and is cut to
`state.LastMessageRunes` (32,000) runes with a `...` ending (`state.CapLastMessage`).

`PaneState.LastMessageFinal` says whether it is the turn's reply or a mid-turn say, the same for all three harnesses: a `message`
entry sets it (Codex `Stop`, Pi `agent_settled`), a `say` clears it, and a Pi error end restores the previous value
with the text. Claude's turn-end reply is usually already its last `say` (the `Stop` `message` entry is suppressed as a repeat), so
`Stop` marks that say final instead. A turn that ends with no reply (aborted or errored)
leaves a non-final message; the app also checks the session is still working before it calls the message live.

## Thinking while the turn runs

`PaneState.LastThinking` and `LastThinkingAt` hold the running turn's newest thinking block (`NoteLatestThinking`: redacted and capped
as a message is), from Claude's transcript, Pi's extension (masters and workers) and a headless Codex worker's reasoning summaries. A
Codex master's thinking reaches no hook, so its latest message is only what it said. `PaneState.LatestMessage` picks what is
served: the thinking when a turn runs (`working` or `blocked`) and it is newer than the last message, never final; else the last message.
`trackWorkerAttention` clears it on any hook that leaves no turn running (`ClearEndedThinking`), so the reply shows again. The wire's
`last_message` (row and request) is that pick; the silent-worker alert reads `LastMessage`, what the agent said.

## Wire

- **Tracker rows** (and stopped rows) carry `last_message` `{text, at, final}` with the text cut to
  `state.LastMessagePreviewRunes` (1000) by `state.LastMessagePreview` when the row is built, so row payloads and snapshot
  churn do not grow with the stored text. `final` is always sent (true: the turn-end reply, false: a mid-turn message); a
  client that finds it missing is reading an older daemon and takes the text as final (nothing is claimed live).
- **`spoken_at`** (tracker and stopped rows; omitted until the agent has said something, and by an older daemon) is
  `PaneState.LastMessageAt`: the time of the latest say or reply. Thinking never moves it, though `last_message.at` can be
  newer thinking, and a turn-end that only marks the last say final leaves it. The class avatar talks on it
  (`class-avatar` `references/behaviour.md`, *Talking*). Additive: no `ServeProtocolVersion` bump.
- **`last_message` request** (`internal/serve/last_message.go`): data `{session_id}`, reply data
  `{session_id, text?, at?}` with the stored full text. A session with a manifest and no text yet gets only `session_id`
  (`text` and `at` omitted). An unknown session (no manifest) fails with `error_code` `session_not_found`; a missing or
  malformed `session_id` fails without a code. An old daemon answers a client's `last_message` with its usual
  `unknown method` error. Fixtures: `last_message_*` in `internal/serve/testdata`. Additive: no `ServeProtocolVersion` bump.
