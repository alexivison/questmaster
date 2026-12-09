# A master's conversation

The Battle Report's chat shows what the user said to a master and the agent's final reply of each turn. Nothing in the
feed carries it: it is kept apart, as thinking is, so no Worker Log filter, plate, narration, `last_message`, attention or
activity code (Go or Swift) can see it, and an old app is unaffected.

## Storage

- `<session state dir>/conversation.jsonl`, one `state.ConversationEntry` `{role: user|agent, text, at}` per line, with its
  own rotation (`state.ConversationLogMaxSize`, 1 MiB, one rolled `.1` file): a live and a rolled file always hold a
  maximal read.
- `state.RecordConversationAt` appends the line, then moves `PaneState.ConversationAt` forward (to the entry's time, or
  just past the last one for an older entry), under the state lock. It changes nothing else in the state, so a prompt never
  alters a plate, narration, `last_message` or attention time. `ResetHandoffActivity` keeps `ConversationAt`.
- `RecordConversationAt` unwraps a user entry's paste (an empty result is refused), and `ReadConversationAt` unwraps and
  drops by the same rules when it serves, so a line recorded with a wrapper or as a cross-session message before that
  shows clean or not at all. Agent entries are never touched.
- Text is redacted (`redactCredentials`), then cut by `state.CapConversationText` to `ConversationEntryRunes` (32,000: the
  `last_message` and `session.send` caps) with `...`. Line breaks are kept.

## Recording (`cmd/hook_conversation.go`)

One path for Claude, Codex and Pi, run after the hook's own state write (like the title), through `HookRunner.RecordConversation`
(nil records nothing). Only a managed agent session that is not a worker records; sub-agents never do.

- User: Claude and Codex `UserPromptSubmit` (`working`), Pi `before_agent_start`. The Pi extension sends the prompt as typed
  in `prompt_text` (`prompt` stays its flattened 180-character line; an extension without `prompt_text` falls back to it).
- Agent: Claude and Codex `Stop` (`done`) `last_assistant_message` (or the transcript tail), Pi `agent_settled` / `agent_end`
  text, unless the run aborted or errored. Pi's text is the extension's `capChatText` cut (3 paragraphs, 1,500 characters),
  as for its `last_message`.
- A prompt counts as the user's only if `conversation.Classify` says so (`internal/conversation`, the one classifier). It
  drops `[FROM:]`, `[MASTER:]`, `[WORKER…]`, `[PR …]` text, the relay-file pointers (`Message available at`, `Worker report
  available at`, `Read and follow the instructions in`) and `<task-notification>`. Each generator's package tests assert its
  output classifies as automated (`message`, `workeralert`, `prstatus`): add one for any new text Questmaster types into an agent.
- Claude Code wraps what it hands the `UserPromptSubmit` hook in tags, and `internal/conversation` looks through both. A
  bracketed paste (the app's send field pastes into a Claude TUI) arrives as `<pasted_content id="X">`, a newline, the
  text, a newline, `</pasted_content id="X">` (the closing tag repeats the id), whole or beside the user's own typed text.
  `conversation.UnwrapPaste` replaces each matching pair with its trimmed inner text and leaves an unmatched or malformed
  tag alone; `Classify` classifies the unwrapped text, so a Questmaster tag inside a paste is still automated. A message
  from another session (a worker report, a peer message, an alert) arrives as `<cross-session-message from-name="…">`
  … `</cross-session-message>`: `conversation.IsCrossSessionMessage` makes `Classify` call it automated whatever it
  holds, tagged or not, since it is never what the user typed.
- The user's own long or multi-line send reaches a Codex or Pi TUI as `My message is in <file>` (`conversation.UserPointer`).
  The hook reads that file (`conversation.ReadPointerFile`: absolute, a regular file named `qm-relay-*.md`, at most
  256 KiB) and records its text, so there is one source and no send-time copy. A missing file records nothing.
- A handoff note typed as a new master's first prompt is skipped: the manifest's `handoff_note_submitted` equals the launch
  ID and the state's `HandoffTurn` is not yet that ID (read before the state write that sets it).
- Not told apart, so recorded as the user's: text a harness injects with no Questmaster tag (a scheduled `/loop` prompt).

## Wire (additive, no protocol bump)

- Tracker rows (and stopped rows) carry `conversation_at` (RFC3339), omitted when none. It moves with every entry: a client
  reads again when it changes, and when the dock switches session.
- `conversation` request (`internal/serve/conversation.go`): data `{session_id, limit?}`, reply `{session_id, entries:
  [{role, text, at}], truncated?}`, oldest first. `limit` defaults to 20 and is capped at 50 (`state.Conversation…Entries`);
  the text totals at most 64,000 runes (`state.ConversationMaxRunes`), older entries dropping first and the newest always
  whole. `truncated` says entries were left out. No entries yet is `entries: []`. An unknown session fails with `error_code`
  `session_not_found`; a bad or negative `limit` fails without a code. An old daemon answers `unknown method`. Fixtures:
  `conversation_*` in `internal/serve/testdata`. Swift: `ConversationPayload`, `ConversationRequest`,
  `DashboardConversationCache` (`app/Sources/Core/Dashboard/DashboardConversation.swift`).
