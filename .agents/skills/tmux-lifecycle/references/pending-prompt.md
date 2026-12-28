# A master's pending prompt

Read this before changing `internal/pendingprompt`, `cmd/hook_prompt.go`, the
`PermissionRequest` hook, `ask_user` in the Pi extension or `prompt.answer`.

A master's blocking prompt is published so the app can answer it while the dialog
in its terminal keeps working; the first answer wins. Masters only: the hook of a
worker, shell or other session returns at once with no decision. There is no CLI
command that answers. That is a **guardrail, not a security boundary**: every
process of the same user can reach the socket and the files.

Claude and Pi are built. MCP elicitation is left out: Claude
sends it to a separate `Elicitation` hook with a JSON schema form or a URL, which
needs a prompt kind of its own (read in the hooks docs, not probed).

## Wire

- The row of an active master may carry `pending_prompt` `{id, kind, asked_at,
  answerable, reason?, questions?: [{header?, text, description?, multi, free_text,
  options: [{label, description?}]}], plan?, tool?, input?}`, the oldest open one.
  `kind` is `question`, `plan` or `permission`.
- `prompt.answer` `{session_id, prompt_id, answers: [{selected?, text?}]}`, one
  answer per question in order. A single-select takes one pick or text; a
  multi-select any picks and text. Reply `{session_id, prompt_id, delivery,
  reason?}`: `accepted` means the waiting hook took the answer and wrote it to the
  harness, never that the agent received it. A gone or already answered prompt is a
  reply with a reason; an answer that does not fit the prompt is an error.
- A plan or a permission is answered `{session_id, prompt_id, decision: "approve"
  | "reject", message?}`; `message` goes with a rejection and is what Claude reads.
- Content is never cut: over `MaxContentBytes`, or in a form the adapter cannot
  answer faithfully, the prompt is published with `answerable: false` and a reason.

## Store

Files in the session's state directory, 0600, removed when the prompt ends; content
never goes to `state.jsonl` or a log. The waiter holds a flock on its record, so a
reader drops the prompt of a killed hook (the watcher sees the record come and go;
the clock tick notices a kill). `prompt.lock` serializes taking, withdrawing and
ending, so of two answers one is delivered.

## Claude (read on Claude Code 2.1.358)

`PermissionRequest` runs `questmaster-prompt.sh` (every tool, timeout 24 h), which
execs `questmaster hook claude prompt`. It must never exit non-zero: exit 2 denies
the call. An allow is printed only for an app answer.

- The dialog is shown while the hook runs, and Claude does not stop the hook when
  the terminal answers. The wait ends on any of: a signal (Esc, exit and a killed
  pane send TERM; so does the hook timeout); the Claude process gone (SIGKILL sends
  nothing); `PostToolUse` of the same call, `Stop`, `StopFailure`, `Interrupt`,
  `SessionEnd`, or a new `UserPromptSubmit` while idle, of the same conversation;
  Claude's session record.
- `<config dir>/sessions/<pid>.json` is **undocumented**, so it is one signal of
  several. Only `waiting` followed by `busy` or `idle` ends a prompt; a missing or
  unreadable file, an unknown field or status means nothing.
- **No sub-agent's prompt is published** (`agent_id` set). Claude awaits a
  background sub-agent's hook before showing the dialog, so waiting would hide it
  (probed). A foreground sub-agent's dialog shows while the hook runs (probed with
  background tasks disabled), but the payload does not tell the two apart.
- A `claude` run by the master's own tools has no terminal and is not published.
- Answer format, as Claude's dialog writes it: `updatedInput` is the tool input plus
  `answers` keyed by exact question text; a multi-select value is the picks in option
  order then the free text, joined by `, `, each JSON-quoted if it holds `, ` or `"`.
  Claude accepts a missing answer silently, so every question must have one.
  Option `preview` is refused by the TUI and not carried.
- A plan's `tool_input` holds `plan` and `planFilePath`, which Claude adds; its one
  declared field, `allowedPrompts`, is marked no longer used, so the plan is all an
  approval covers. An allow without `updatedInput` is ignored, so an approval
  carries the input back unchanged. A master started in bypass mode returns to it.
  The terminal can edit a plan before approving, so `PostToolUse` ends a plan
  prompt by tool name.
- A permission allow is a bare `{"behavior":"allow"}` and grants that call only.
  Claude honours it on its built-in dangerous-`rm` check too, so the only allow
  ever printed is one the user sent.
- That check denies itself after 2 minutes in bypass mode: the hook is not stopped,
  no tool event fires, and only the session record changes. The record ends the
  prompt; without it the prompt stays until `Stop`, and an approval sent in between
  reads `accepted` while Claude ignores it (probed: the command did not run).
- The payload does not say why Claude asks, so the app cannot show the dialog's
  warning or that countdown.

## Pi (read and probed on Pi 1.6.1)

The extension provides `ask_user` to a TUI master: question, options with
`id`/`label`/`description`, `allowOther`, one choice. It shows the dialog with
`ctx.ui` and, while it is open, runs `questmaster hook pi prompt`; the first answer
wins. Workers, headless Pi and plain Pi sessions get nothing from it.

- **Register it at `session_start`, never while loading.** Two extensions that
  register one tool name while loading make Pi exit 1 at startup, and a user may
  have an `ask_user` of their own. Conflicts are checked at load only, the `-e`
  extension is ordered first and the first registration of a name wins, so the
  model sees one `ask_user`, ours, and the user's file is left alone. Probed
  through `/reload` and `/new`. A Pi that checked later registrations too would
  need this looked at again.
- Waiter protocol: the question as one JSON line on stdin, `{"selected": n}` or
  `{"text": "..."}` back on stdout, then `taken` on stdin if the dialog had not
  closed first. Only then does `prompt.answer` say `accepted`.
- The dialog closing in the terminal sends the waiter `SIGTERM`; Pi gone closes
  its stdin. Either removes the prompt.
- Options that share a label are published as not answerable, since an answer
  names labels.

## Codex (read in rust-v0.172.0 source; not built, never run)

- Only `item/tool/requestUserInput` blocks. The tool works in Plan mode, or in
  default mode with the under-development `default_mode_request_user_input`
  feature, which Questmaster does not turn on. `request_user_input_async` does not
  block: its questions are an agent message, answered by an ordinary user message,
  and are not published.
- A TUI master needs a second app-server client that subscribes with
  `thread/resume` to the manifest's `codex_thread_id`, and only if
  `thread/loaded/list` holds it: resuming an unloaded thread would load it. It must
  never reply, not even with an error, to a request it does not publish, since the
  first reply wins and settles the request. A later subscriber is asked again.
- The server drops a late reply and sends `serverRequest/resolved`, also on an
  interrupt, and the TUI closes its overlay on that.
- Questions take one choice and require options. An answer is `[label]`; own words
  are `["None of the above", "user_note: <text>"]`, as the TUI writes them.
- A non-blocking request (default mode) is answered empty by the TUI's countdown.

Check live: the second client's resume leaves the TUI's session unchanged; the TUI
closes its overlay when that client answers; the model reads both answer forms;
ignored approval and tool requests do not stall the TUI; after `/new` or `/resume`
the manifest has the new thread before a question; a Plan mode question reaches the
client at all.
