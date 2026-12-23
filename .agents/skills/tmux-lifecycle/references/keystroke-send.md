# Keystroke sends to a TUI

A send to a TUI agent first tries its native inbox (`Runtime.Send`). When the native send is
unavailable (`agent.ErrInboxUnavailable`), `message.deliverToPane` (direct sends, reports and
broadcasts) and `message.notifyPane` (alerts) fall back to tmux keystrokes: the text, a pause, Enter,
then a look at the input box ("The look after Enter").

A Claude TUI with no session record has no native inbox. It is still starting, or it is held at a
dialog such as Claude's workspace-trust prompt for a folder it has not trusted. Enter in a dialog
picks its highlighted choice, so a keystroke send to one answers it. The fallback is checked, so a
send never answers a dialog.

## The prompt check

`message.keystrokeCheck` is the check every keystroke fallback runs. `tmux.Client.SendWithPaneCheck`
runs it after the target is resolved to its pane ID, with the pane's send lock held and the pane out
of copy or choice mode (`waitIdle`; that does not mean the agent is idle), and before any text is
typed. Only a Claude pane reads its screen (`tmux.Client.CaptureScreen`, `capture-pane -e`, on that
pane ID). The send goes ahead only if `tuiscreen.Refusal("claude", screen)` is empty: the idle input
box, empty, between two rules. These fail it: a dialog (one that prints a hint such as `Esc to
cancel`, or numbered choices, like the workspace-trust prompt), a busy screen (`esc to interrupt`),
typed text in the box, and a screen with no input box yet.

Pi and Codex keep their fallback as it was, with no screen read before typing, except for `session.send` (below).

## The look after Enter

Enter can be lost: the text then sits in the input box while the send says `submitted` (seen 2026-12-10).
So every keystroke send, on Claude, Pi and Codex, reads the screen after Enter, still under the pane's send
lock (`tmux.Client.confirmSubmit`, with `tuiscreen.InputBox(harness, screen, text)` as its reader). It looks
every 40 ms for up to 400 ms (`boxWindow`); live Claude and Pi TUIs emptied the box within 60 ms.

1. The box is empty, having held the text: `submitted`.
2. The box holds exactly the text (`BoxHolds`): one more Enter, alone, and a second look. The text is never typed again.
   No second Enter goes to a pane in copy mode, where it would not reach the agent.
3. It still holds the text: `tmux.ErrTypedNotSent`, not `submitted`. `qm send` prints an empty `delivery` with a
   `note` (and the warning on stderr) that says the message is typed but not sent and must not be sent again;
   `session.send` replies an empty `delivery` with that as its `reason` (`message.TypedNotSent`). It is not logged in
   the Worker Log. `send all` names those workers in `note` only: `held` stays the list where nothing was typed.
4. Anything else, a screen that cannot be read included (`BoxUnknown`): no second Enter, since Enter in a dialog picks an
   option. The label stays `submitted`, and the `note` or `reason` says it was not confirmed. A box that is empty but
   was never seen to hold the text (a TUI that draws late) is not confirmed either.

`InputBox` compares without white space, so a wrapped or many-lined text counts as held. Claude shows a long paste as a
chip, `[Pasted text #1 +4 lines]`, which counts when its number is the text's count of line breaks. A slash command
is never held (it opens a menu, and may open a picker), nor is the text beside a draft, a part of it, or a box with a
dialog hint. The working screens count: Claude queues the text and empties the box, and a working Pi draws
`── ⠦ Working ───` as the box's upper rule, which `Refusal` does not take for a rule. Claude's and Pi's screens were read
live (2026-12-23, idle and working); Codex's layout is from its source and one idle pane.

The look is inside the send's deadline: `sendSubmitReserve` keeps room for both Enters and both looks, and a
deadline that ends during a look is case 3 or 4, never a transport error. The lock is held for about
0.3 s, 0.7 s with a second Enter and 1.1 s for case 3.

An alert that comes back as `ErrTypedNotSent` is done: `worker-attention` acknowledges the episode and `pr-status`
moves its cursor, each with a line in the daemon's log. Were it left pending, the next pass would type a second copy
into a Pi or Codex box. A launcher's report is an error instead, so the question is not marked reported and
`worker-attention` still alerts about it.

## A send from the user (`session.send`)

The Battle Report sends the user's own words through `message.Service.SendUser` (serve mutation
`session.send` `{session_id, text}`, reply `{session_id, delivery, reason?}`). The text goes as typed, with
no `[FROM:...]` tag, less its trailing blank space (spaces, tabs, newlines): a Claude TUI pasted text ending in a newline
took the Enter after it as another line, so the send sat typed in the box though it reported `submitted` (seen 2026-12-10). Beside it, in process only, the native message carries `agent.InboxMessage.FromUser`:
a headless Pi or Codex worker's open question takes it as the user's answer (`mayAnswer`), as it takes
`[FROM:external]` from `qm send` in a shell; untagged text without the flag is an ordinary message, and
the user's text reaches the launcher exactly as typed. A Claude
TUI, a master or a worker jumped to its TUI (any Claude manifest whose mode is not headless), skips the native
socket and is typed into at once (`typedAsUser`): Claude Code frames whatever arrives on its socket as "another
Claude session sent a message", so only typing reads as the user. A headless Claude worker has no screen and
keeps the socket, with that peer framing; Codex and Pi try their native inbox first (`accepted`), then type. Typing
reads the screen on every harness, Claude, Pi and Codex alike (`paneCheck` with `every`;
`tuiscreen.UserRefusal(harness, screen)`), and a screen it does not positively know as an idle, empty input box
is a refusal. A refusal types nothing and returns
`delivery: ""` with the check's `reason` (a `*message.HeldError`, turned into the reply, not an error).
A working Claude TUI (seen live on a Haiku pane) keeps its empty `❯` box and prints `esc to interrupt` in the status
line under it, and what is typed queues (`Queued`) and runs as its own user turn after the running one. `UserRefusal`
therefore lets that one hint pass in the status lines for Claude, and nowhere else: the hint inside the box, any other
dialog hint, typed text, or a dialog that replaces the box is still refused. Pi and Codex are refused while working (their
working screens are unobserved), and a relayed message and the switch back to headless use the strict `Refusal`. A real
permission dialog on a working Claude has not been captured; the box rules above are what keep it out.
A Claude TUI gets the text as a bracketed paste (`tmux.Client.PasteWithPaneCheck`), whatever its length or
line count, so the transcript shows the user's own words and a newline stays in the prompt: `load-buffer -b
qm-send-<random> -` with the text on stdin (a command argument cannot carry it; tmux limits one to about 16 KB, so
the runner must be a `tmux.InputRunner`), then `paste-buffer -p -r -d -b <name> -t <pane id>`, then the same 200 ms
pause and Enter as a typed send. `-p` wraps the paste in bracketed-paste markers, `-r` keeps newlines as they are
(tmux would turn each into a carriage return), `-d` deletes the buffer, and a failed paste deletes it itself.
Control characters other than newline and tab are dropped first (`pasteSafe`): an escape could end the paste early.
There is no length limit beyond the serve mutation's 32,000 runes, and no relay file. Pi and Codex TUIs, whose
keystroke fallback is unchanged, still go by a file for text over 200 characters or with a newline, with a pointer in
the user's voice ("My message is in <path>..."); a relayed message to any harness keeps its pointer.
An unknown session is `session_not_found`; empty text, a plain terminal session and a session whose
tmux session is gone are errors. Tests: `internal/message/send_user_test.go`,
`internal/serve/session_send_test.go`.

## Outcomes

- At its prompt: the text and Enter are typed, and the send is `submitted` unless the look after Enter
  still finds the text in the box. For an alert, its own
  `beforeSend` check runs after the prompt check, still under the lock.
- Not at its prompt: nothing is typed, and the send is held (empty label). An alert stays pending, and
  its job tries again on the next pass (`worker-attention`, and `pr-status`). A direct send (`send
  <id>`, `send master`, `send all`) is not queued, so its sender sends it again. `questmaster send`
  says so: `delivery` is empty, `note` says nothing was delivered and to send again later, the same
  sentence goes to stderr as a warning, and `send all` lists the held workers in `held`. A held message
  is not logged as an instruction or a report in the Worker Log. A launcher's report that is held is an
  error (`cmd` `reportToMaster`), so the question is not marked reported.
- A worker's report to its master (`message.Report`, every `send master`, a launcher's question included) ends with
  a worktree line, `[worktree: <branch> @ <sha>, <clean|N uncommitted files>, <pushed|N commits not pushed|no upstream>]`,
  from one bounded (2 s) `git status` in the worker's recorded cwd at send time (`internal/message/worktree.go`). It is
  left off when the cwd is not a checkout or git fails, and it never fails the send. Being a second line it makes
  the report go by relay file on the tmux path; that pointer shows the report's first line (`reportPointer`). The Worker
  Log records the report without the line.
- The screen cannot be read: nothing is typed, and the send errors.

Questmaster never answers a dialog. The trust prompt stays for the person. Once they answer it, the
next send goes through: over the native inbox once the session record exists, or by the fallback at
the prompt.

A jump to a TUI in an untrusted folder releases the delivery lock after its 10 s inbox wait
(`waitForTUIInbox`), so the next message to that TUI takes this path.

## Where the code and its tests are

`internal/tuiscreen` (`Refusal`, `UserRefusal`, `InputBox`) holds the screen layouts. A switch back to headless
(`session.requireQuietTUI`) and the keystroke check both ask it. Tests: `internal/tuiscreen/screen_test.go`
for the layouts, `internal/message/dialog_test.go` for the sends, `cmd/send_held_test.go` for the CLI
output and the launcher report, and `TestSendWithPaneCheck_RefusalTypesNothing` and the `TestPasteWithPaneCheck…` tests in
`internal/tmux/tmux_test.go`; `TestIntegrationPasteLandsIntactAsABracketedPaste` runs a real pane. The look after
Enter: `internal/tuiscreen/box_test.go`, `internal/tmux/send_box_test.go`, `internal/message/submit_check_test.go`, the
`not_sent_test.go` of `workeralert` and `prstatus`, and
`TestIntegrationSendIsSubmittedOnceWhenTheBoxSwallowsAnEnter` on a real pane.
