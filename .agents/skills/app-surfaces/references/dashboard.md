# Dashboard (the Battle Report)

The user sees this page as **Battle Report**: the View menu item (`Keymap.Command.toggleDashboard`) and the header button's tooltip. Code names stay Dashboard.

A full-window page the user toggles to, for watching every master and its workers at once: a sidebar (Projects, Attention and Unrated Quests) at the
left, a list of groups beside it and a detail pane at the right. Not a region: the page keeps its own keyboard state (below).

- **Toggle.** The header's Dashboard button (leading end, after the tracker toggle) and `Keymap.Command.toggleDashboard` (⇧⌘B, as the other surface toggles are ⇧⌘ and a letter; no other ⇧⌘B in `Keymap` or the
  menus; View menu, and a `CommandKeyActions` entry because the terminal eats the chord). `NavigationStore.isDashboardMode` is a mode flag like Zen
  Mode: `focusedRegion` reads `.terminal`, the native-control moves step aside, the four navigation chords become the page's own
  (`CommandChordRoute.dashboard`, Keys below), and the page and Zen Mode exclude each other. The page does not change `AppNavigationState`, so toggling back restores the layout and the focused region exactly.
- **Layout.** `MainSplitView` keeps the tracker, terminal and dock at their own frames and covers them with the page: the page's frame is
  the planner's terminal frame for a window with no tracker and no dock, and the header takes that plan's full width. The terminal is not
  resized, so tmux does not reflow. The tracker, the dock and the terminal pane are hidden while it shows (hidden, never removed: the
  Ghostty surface and its tmux client stay). Every page switch goes through `MainSplitView.show(_:)`, which tells the terminal first
  (`onTerminalWillShow`: un-occlude and draw) and, once the pane is hidden, `onTerminalDidHide` (occlude), so a later transition can wrap
  them.
  The same switch sets `ShellPages` (Core), one `PageVisibility` flag per page: a hidden `NSHostingView` keeps updating and its views never get
  `onDisappear`, so the 1 Hz duration clock (`TrackerPulseSubscription`) runs only for a page that shows, and a hidden page's live times read no
  tick. Showing a page redraws its times from the instant of that redraw, so the first frame has the current time. While the Battle Report shows, the
  tracker holds its projection and the Worker Log and Watcher stores sync with `isVisible` false (`ShellPages.dockReads`), so none of the three reads or
  redraws under the page. When the terminal page starts to show (`PageVisibility.onShow`, run synchronously before the panes un-hide) the tracker takes the
  latest snapshot at once and the two docks sync again: each pulls from the cursors it kept, so the Worker Log may show its previous lines for the one read it takes.
- **Leaving.** Only the user leaves: Esc, the toggle, Focus Terminal, a dock command (which also shows that dock), the tracker
  toggle (which only leaves; the tracker stays as it was), or a session switch (`attachSession`, so a row's jump and the session chords).
  `NavigationStore.focus` does not leave: the terminal asks for focus by itself after a session attaches, and that must not close the
  page. Its click monitor ignores a hidden ancestor, so clicks on the page never reach it.
  *A session started from the page* (⌘N or a quest's start, both through `AppDelegate.presentNewSession`; decided 2026-12-14) does not leave either:
  its `onSuccess` attaches the terminal under the page (`activateTerminalSession`, which never calls `leaveDashboard`; focus goes back to the page's
  view) and asks `DashboardStore.selectWhenListed` to move the cursor, so the pane, to the new row. The row is not in the held snapshot, so the
  navigator keeps a pending selection (`DashboardPendingSelection`, `DashboardNavigator.select(whenListed:now:)`): a rebuild that lists the row
  moves the cursor to it, as a jump (the pane settles at once and the list scrolls to the group). The keys stay in the area that had them.
  The wait ends on the move, on any move of the user's (key, click, the page opening, a newer request) and after `DashboardPendingSelection.lifetime`
  (30 s: a row hidden by the project filter (a set of projects, below), or never created, leaves nothing behind). A hidden page takes none; opening lands on the attached session.
- **Keys.** The page takes the keys while it shows (`DashboardHostingView.keyDown`); every plain press goes to `DashboardNavigator.handle`
  (Core, `DashboardStore.navigator`) and is always taken, so none reaches the terminal. Three areas, left to right: the sidebar
  (`DashboardArea.sidebar`), the sessions list, and the right column, a stack of panels (`DashboardArea.column`, today the detail pane alone). The list has the keys when the page opens
  (`DashboardNavigator.open`), with the cursor on the attached session's row (a worker's too), else the first row; a rebuild keeps the
  cursor on its row while it is listed, else it lands again. The cursor is one row. A row's pull request lines are not stops: j/k still walk sessions only, and a click on a line opens the pull request in the browser (below). **The key map:**

  | Where | Key | Does |
  |---|---|---|
  | sidebar | j / k (and the arrows) | next / previous stop, the projects, the Attention rows then the Unrated Quests rows as one list, wrapping at the ends |
  | | `gg`, `G` | first / last stop |
  | | Return (keypad Enter) | a project: toggle it in or out of the project filter (the active rows are the set). An Attention row: jump to its master, as Return on a list row does. An Unrated Quests row: open the Quest Log on that quest |
  | | Esc | clears the whole project filter (every project in the set) if one is set; with none, leaves the page |
  | | l, h | nothing (sideways between areas is ⇧⌘H / ⇧⌘L only; ⇧⌘L from an Attention row selects its master's row first, so the list and the pane show it) |
  | list, on a master | j / k (and the arrows) | next / previous master, skipping the workers, wrapping at the ends |
  | | `gg`, `G` | first / last master |
  | | l | a master with workers: the cursor goes to the group's first worker. One with none: nothing |
  | | h | nothing |
  | list, on a worker | j / k (and the arrows) | next / previous worker in the same group, in the tracker's order, whatever its status (decided 2026-12-11: every worker has a full row; the quiet line is gone). Past the last worker j goes to the next master (wrapping from the last group to the first master); before the first, k goes to the group's own master |
  | | `gg`, `G` | first / last master |
  | | l | nothing |
  | | h | back to the group's master |
  | list, on any row | Return (keypad Enter) | jump to the row, as a double click does (`attachSession`) |
  | | `f` | open or close the Action filter menu |
  | | `i` | put the keys in the message field (also from the pane) |
  | | `e` / `E` | the Edit Session / Edit Repo sheet for the cursor's session, a worker's too (the tracker's keys; decided 2026-12-10) |
  | | `d` | delete the cursor's session, after the tracker's confirmation |
  | | `y` | copy the cursor's session ID |
  | pane | j / k | scroll a line (`DashboardPaneScroll`); Ctrl-F/B a page, Ctrl-D/U half a page, `gg`/`G` top and bottom |
  | | h, l | nothing (⇧⌘H goes back to the row) |
  | message field | Return / Shift-Return / Esc | send / new line / leave the field, back to where the keys were |
  | anywhere on the page | ⇧⌘J / ⇧⌘K | the cursor to the next / previous master's row (`moveMaster`; wraps; from a worker, its own master going up and the next master going down; the area with the keys does not change). j/k on a master are the same step |
  | | ⇧⌘H / ⇧⌘L | one area left / right: sidebar, list (onto the row), pane (`moveArea`; no wrap, the sidebar skipped while it has no stops), as the terminal view's region chords step regions |
  | | Esc | leave the page (an open filter menu closes first) |

  h and l are the app's `cycleLeft` / `cycleRight` keys, so the left and right arrows are the same. *Between the three areas the keys move only with ⇧⌘H / ⇧⌘L*
  (`moveArea`, decided 2026-12-10, as in the terminal view): h, l and the arrows never cross an area, and where they used to (l on a worker or a master with no workers, h on a master, h in the pane,
  l in the sidebar) they do nothing. *The list is a two-level tree* (decided
  2026-12-10): masters, and under each its workers. j/k walk the level the cursor is on; l steps into a group's workers, h steps back out to the master
  (`DashboardNavigator.handleRows`, `move(by:)`); a click on a worker selects it and j/k then walk its group. Moving to the pane is only by ⇧⌘L: j and k never leave the list for it. A focused pane
  lifts its frame (`OutlineLook.frame`), as a focused dock panel's does. The list scrolls the cursor row into view (`DashboardListView`, *Scrolling* below: the rows are a plain
  `VStack`'s own children, never a `LazyVStack`, whose estimate, place and item-phase cycle hung the main thread for minutes in a scroll on
  2026-12-08; `testDashboardListScrollsWithoutDrawingRowsAgain` keeps it so); the pane scrolls through `DashboardPaneScroller`, which finds the pane's scroll view and applies each new
  `paneScroll` request (a new selection starts at the top). Page and half-page keys are not taken on the list (the tracker takes none either).
  - *Session actions* (decided 2026-12-10): `e`, `E`, `d` and `y` are the tracker's set (`ListCapabilities.tracker` less ⌃j/⌃k, which the page's own chords replace; no
    recolour or mark key exists on the tracker either) and act on the cursor's row, a master's or a worker's, from the sessions list only (the sidebar and the pane
    take none). `DashboardNavigator` answers with `DashboardKeyAction.sessionAction(WorkerLogSessionAction, id)`; the App runs it through
    `AppDelegate.runSessionAction`, the path the Worker Log's keys and tab menu take, so the Edit Session and Edit Repo sheets, the delete confirmation
    and its recovery (`TrackerCommand.delete`: the terminal switches away first, or clears, when the deleted session or one of its workers is attached) are the
    tracker's own. The sheets and the confirmation open over the page as in-window modals: Esc closes the modal and not the page, and the keys return to
    the list after (`deferFocus`). The tracker is hidden but alive under the page, and its projection is held, so its by-id sheet lookups read the latest snapshot
    while the page is covered (`TrackerRootView.latestSession`).
  - *Context menu*: right-click on a row (the click target's layer) gives the tracker row's and the Worker Log tab's menu, "Edit Session…", and nothing more. Choosing it
    selects the row as a first click does, then opens the sheet. A deleted worker's row hands the cursor to the next worker of the group, else the group's master.
  - *After a delete* (`DashboardCursorRecovery`, applied by `DashboardNavigator.update(rows:attachedSessionID:neighbourOnLoss:)` to any rebuild that loses the cursor's
    row, a filter excepted): a worker's cursor goes to the next worker of its group, else its master; a master's to the next master, else the one before it (its workers go
    with it); a candidate that is gone too is skipped, and with none left the cursor lands as on opening. The pane follows the cursor. The attached session does not
    decide it.
  - *Back to the list*: ⇧⌘H or ⇧⌘L that brings the keys back to the sessions list from another area brings the cursor's group into view
    (`DashboardNavigator.moveArea`, `revealCursorGroup`), so a cursor the user scrolled away meanwhile shows the list has the keys (2026-12-11).
  - *Filter*: `f` on a row (the Worker Log's `toggleFilterMenu` key) opens or closes the Action filter menu (`DashboardStore.handle`); Esc
    closes an open menu before it would leave the page. An open menu holds the keys, as the Worker Log's does (`WorkerLogFilterKey`): j and k
    (and the arrows) move its cursor, Return and Space tick the row, `f` and Esc close it; none of them reaches the list (2026-12-11). No `/` and no quest key: quests live in the Quest Log modal.
  - The cursor and the pointer are independent: hover moves no cursor. A click selects (below).
- **Click model** (`DashboardNavigator.click(_:count:)`, Core). The first click on a session's row selects it at once: the keyboard cursor moves
  there, so the pane follows, and the sessions list takes the keys if it had not. The second click of a double click jumps (the same
  `attachSession` path as Return). The two gestures run together (`onTapGesture` and a simultaneous `TapGesture(count: 2)`), so selecting
  never waits out the double-click interval. They sit on the row's own layer under its content, which also carries the row's look and hover (`stateRow`): the content over it
  takes no hits (the portrait, the header line and the text column are `allowsHitTesting(false)`; the pull request lines take their own hits, which open the pull request). A `stateRow` on the content itself puts a hit shape over the click target and swallows every click:
  that was the live bug of PR #732, kept from coming back by `testDashboardRowTakesClicks` (a real mouse event
  through the hosting view; it fails on the old layering). The self-test windows are never active, so a SwiftUI scroll view hands them no click:
  the test hosts one row, not the page. The pane has no Workers section any more (v10): the list's worker rows are the way to a worker.
- **Actions.** Two: the jump, and the message field below. The jump is a double click on a row, or Return: `attachSession`, which leaves the page and
  attaches that session. A headless worker takes the same path as a click on its Worker Log tag or the tracker's circle, so it switches to its TUI
  under the same rules. A click on a PR line (a row's or the pane's) opens it in the browser. Everything else is watching. The page was watch-only until 2026-12-08, when the
  user reversed it (qst-1796712073): the field sends one message at a time, it is not a chat, and replies show in the pane as they arrive.
- **Message field** (`DashboardComposeView` in `DashboardPieces.swift` over the shared `FormTextArea`; Core `DashboardCompose`, `DashboardStore.compose`).
  At the foot of the detail pane, for a master and a worker alike: a multi-line box across the pane's whole content width, one height for every selection (`DashboardFigureLibrary.fieldHeight`, Core `DashboardComposeField.height`: the tallest idle slot over every class and familiar and `composeFigurePadding` above and below it, rounded up to 5, never under `DashboardLayout.composeHeight`, 90, which holds while no art is measured; decided 2026-12-11 so the field never jumps with the selection; 210 today, paladin's 180 and 30), the placeholder
  `Send a message to the session...`, the quill (`castEditQuill`, a `ChromeIconButton`) at the right end of a transparent strip along the field's
  bottom (`FormTextArea.toolbarHeight`, `DashboardLayout.composeToolbarHeight`: the quill's height and 5 above and below it, so 30 in all; the quill stands 10 from the right edge). The strip is inside the
  border and has no fill or divider; the text and its scrolling end above it, so nothing runs under the quill. The field sits 20 in from the pane
  frame's sides (the pane's padding) and 25 above its bottom edge (`composeBottomInset` on top of the padding), as the design draws it, and 10 under the Log's bottom (the pane's spacing). The design draws attachment chips (`filename.png x`) in the field; they need a backend and are not built. It sends to the session the pane shows
  *The figure* (decided 2026-12-10; stood beside the field until #792, in the Log from then until 2026-12-11, and since then *inside the field's box*, the user's mock: the figure and the input read as one; `DashboardFigure` in `DashboardFigure.swift`, placed by `DashboardComposeView`; Core `DashboardFigureSlot`, `DashboardComposeField`).
  The selected session's figure stands at the left of the field, inside its border: its soles on the bottom padding (`DashboardLayout.composeFigurePadding`, 15, the same on the left), whatever its height. The text area runs to its right and starts `composeFigureGap` (20) after the slot
  (`FormTextArea.leadingInset`, Core `DashboardComposeField.textLeadingInset`; the quill stays at the bottom right, the placeholder at the top of the text area). The slot's width therefore sets where the text starts, per class, and an empty slot (no art, or not decoded yet) leaves the text where it always began.
  The figure is `.id`-keyed by session, takes no clicks (it is `allowsHitTesting(false)`, so a pose or its effects may draw past the slot and out of the box, unclipped), and a click anywhere in the box puts the keys in the text: the figure's strip takes the click and asks the store for focus
  (`DashboardCompose.requestFocus`), the text area takes its own. *It plays what the tracker's avatar plays*, through the same machinery (`TrackerAvatarStage`: `TrackerAvatarDirector`,
  `TrackerAvatarEventDetector`, the fidgets and one wake timer), fed the *selected* session's row instead of the attached one's: the steady poses (working, a master's per-tool
  poses, pondering, calling out when blocked, idle), the bow at a turn's end, enters and finishes, the calling-out bubble, and for a master the cues of its workers'
  exchanges (`last_exchange`: spawn, message, report); a familiar plays none, as in the tracker (`class-avatar` `references/behaviour.md`). A master shows its class's art; a worker
  its master's class's familiar (`TrackerAvatarCatalog.art(for:)`). *A new selection starts from that session's state of the moment*: a different selection is a baseline for
  the director and the detector, so no stale cue plays for an event from before it was selected. The view reads `DashboardStore.figureSessions` (the tracker's rows, whole,
  while the page shows; empty while it is hidden) and nothing else of the store. *Decided 2026-12-10*: a worker's familiar draws at the *master's* Small pixel
  (`TrackerSpriteSize.small`, 1 pt to an art pixel, whole backing pixels), not half of it as the tracker's Small does: familiar art is drawn at a higher resolution and a canvas is about 260 x 188,
  so at 1 pt a familiar draws twice the tracker's Small familiar (the tracker's own familiar size is unchanged). On a 2x display the only crisp
  steps are 0.5 pt (1 backing pixel) and 1 pt (2). *The slot is the figure's own*: each class's figure and each familiar has a slot of its own. Core measures nothing itself: each art set's figure is read from the PNGs of the frames it *stands in* once (`TrackerAvatarAnimation.figureFrames`: the idle's rest frames only, the still and the breathing;
  every other pose, the fidgets and the effects are left out, decided 2026-12-11 after all frames made slots up to 170 wide: a pose or its effects may cross the text beside it or leave the box for as long as they play), as how far it reaches left and right of its body column (`body_column`, the same anchor the tracker
  centres on) and up from its sole, the furthest each way and the tallest over those frames (`TrackerAvatarSprites.measureFigureExtent`, run off the main thread by `DashboardFigureLibrary.warm()` at launch; a slot asked for before it finishes is empty, and is drawn again when it has; the field's height measures every art set the same way, once).
  `DashboardFigureSlot.fitting` (Core, tested) makes the slot: its width runs from the figure's leftmost to its rightmost opaque pixel and its height is the tallest frame, each rounded up to 5; the figure's box is centred on its
  body column, so a figure with a staff on one side reaches into the slot's left by the difference of its two sides (`figureOffset`). Slots today run 35 to 120 wide and 70 to 180 tall (masters 125 to 180; wizard 75 x 150, paladin the tallest at 180). The figure is a `TrackerAvatar` (the avatar's
  `CAKeyframeAnimation` rigs over the tracker's decoded frames in `TrackerAvatarLibrary.sprites`: a selection swaps the sprites in place, so a class decodes once, off the main thread), and Reduce Motion is honoured as in the tracker. *It costs nothing while the page is hidden*: the view reads `pageVisibility`,
  `TrackerAvatarView.isPaused` stops its animations and blink, and `TrackerAvatarStage.stop()` drops the timer, the director's queue and the detector's baseline; showing the page feeds the stage
  again from the rows of that moment, so nothing that happened while it was hidden plays as a cue. Its art loads on the background prefetch queue like the tracker's: the figure's view pins the pose it shows (`TrackerAvatarSprites.pin`), and the slot is empty until the frames have landed.
  through `session.send` `{session_id, text}` (`ServeMutationRequests.sessionSend`; reply `{session_id, delivery, reason?}`, the contract fixtures
  `session_send_*.json`; the backend reads each TUI's screen before typing, `tmux-lifecycle` `references/keystroke-send.md`).
  - *Keys.* `i` (`Keymap.Action.composeMessage`) from the list or the pane puts the keys in the field
    (`DashboardArea.compose`; the navigator keeps the area it came from, and the cursor stays). In the field the text takes every key
    but three, which `DashboardNavigator.composeKey` reads: Return (or keypad Enter, ⌘Return) sends, Shift-Return is a new line, Esc leaves the field
    (not the page) and returns the keys to the area they came from. An input method's marked text takes Return and Esc first. Clicking in the field enters it
    too; the field losing the keyboard otherwise returns the keys and the page's view takes the keyboard back (`onFocusPage`), so the page is never left dead.
    ⇧⌘H and ⇧⌘L, ⇧⌘J and ⇧⌘K work from the field as everywhere on the page. This differs from Settings' multi-line fields, where Return types a line break:
    the field here is a one-shot send, as the user's brief said.
  - *Drafts and outcome.* The text is a draft per session (`DashboardCompose.drafts`), so it waits when the cursor moves away and back, and a session that
    leaves the page takes its draft. One send per session at a time. *The field clears at once when Return sends* (decided 2026-12-10, it cleared when the reply landed
    before): `DashboardCompose.begin` drops the draft and keeps the text in `sending[sessionID]` (a master's pending bubble already shows it in the Log; a worker has none, the same rule).
    `accepted` or `submitted` needs nothing more. `held` (the reply's `reason`, which is the screen check's: dialog open, text in the prompt, unknown screen) or an error makes `finish` put the text back into the draft
    for an edit and a resend, only while the draft is still empty: text written meanwhile is never overwritten. `DashboardCompose.drafts` is observed, so the field's view redraws at both moments. A
    session whose pane shows a chat (a master; `DashboardPane.showsChat`) carries the outcome in the chat's bubble (below) and has no status line. Any
    other (a worker, or a master on a daemon without the conversation read) has the status line above the field in `AppFonts.chat`: `Accepted` or
    `Submitted` in `textMeta` for 3 s, `Held: <reason>` or `Not sent: <error>` in the Blocked colour for 8 s (`DashboardSendOutcome.lifetime`;
    `DashboardController` schedules the expiry), and any typing drops a refusal's line. The labels say what happened and never "received".
    *While a send is in flight the field is disabled* (decided 2026-12-09; `DashboardCompose.isInputDisabled(for:)`, Core, per session): no typing, Return sends nothing, and
    it wears the shared disabled field look (`OutlineLook.fieldDisabled`: `item` border and meta text, focused or not; `FormTextArea.isDisabled`). It keeps the keyboard, so Esc and the area keys still work and typing
    resumes the moment the reply lands (sent: stays empty; held or failed: text put back). The field is empty while disabled. A send with no reply ends through the socket's 35 s read timeout, a failure like any other (`ServeMutationTimeout.standard`).
  - *Receipts in the chat* (`DashboardReceipt`, `DashboardPendingSend`, Core `DashboardCompose.pendingSends`). A send to a master makes a user bubble at
    once (*sending*), which `finish` moves to *sent* (`accepted` or `submitted`: the harness's socket or the screen took it, not that the agent
    has it), or to a refusal: *held: <reason>* or *not sent: <error>*, the bubble outlined and its mark in the Blocked colour, the draft put back. The
    refused bubble goes when the text is edited, the next send starts, or the session leaves the page. When the conversation holds the message
    (`DashboardChat.unmatched`: a user entry with the same words, ignoring spacing, from the send's time on, one entry per send) the bubble is
    that entry and its receipt is the daemon's: *queued* (`queued` and no `taken_at`: the agent was mid-turn, so it waits) or *taken*
    (`taken_at`). An entry with neither (a daemon before receipts) shows no mark: nothing is claimed. *Taken* shows no word either (decided 2026-12-09: the settled state needs none; `DashboardReceipt.showsMark`, Core): only the time and avatar. The marks that show are sending, sent, queued and the refusals. The mark is words in `AppFonts.chatTime`
    before the time under the bubble (the user's line: mark, time, avatar), `line` grey (`DashboardChatEntryView`); only a refusal takes a colour, through `statusKind`. The bubble's text is dimmer while the message is not sent, as Claude Code's TUI dims one it has not taken: `DashboardReceipt.dimsText` (Core; *sending*, *held* and *not sent*) maps to `textMeta` instead of the body step `textBody` (`DashboardChatDesign.theme(for:dimmed:)`, Markdown inside dims with it), and *sent*, *queued* and *taken* are full. No fade: the bubble is rebuilt when the conversation holds the message. At most
    `DashboardCompose.maxPending` (8) bubbles a chat; opening the page drops delivered sends the conversation never held. A worker has no
    bubbles.
- **Looks** (`DashboardLook`, Core; the one place for both). Two things, with two rules. The cursor is a pure cursor (`RowLook.cursor`): while the
  sessions list has the keys and no modal is drawn, the cursor row takes the lighter `item` fill, when the keys leave, it goes. The group's `panel` surface is the selection instead (`DashboardLook.groupIsLit`, a slice per row, rounded at the
  group's ends): the group of the session the dock shows stays lit whichever area has the keys (the list, the pane or the message
  field) and goes only while a modal is drawn. `DashboardRowView` takes the decision as one input, `groupLit`, so rows of other groups draw nothing new
  when the keys move; the cursor input still follows `areaFocused`. The pointer is the standard hover
  (`RowLook.hovered`, through `stateRow`): a 1pt `line` outline, no fill, on the row under it only. A cursor row keeps its look under the pointer.
- **Rows** (the v6 design, 2026-12-11; `Dashboard View (Master Focus)`, `Dashboard Master Item`, `Dashboard Worker Item`, `Dashboard Item Section` and `Dashboard List Pull Request Item` in `Desktop/Dashboard layouts/v6`). One group per master in the tracker's order (`TrackerShellSection.plateSessions`): the master's row first, then **every worker as a full row**, whatever its status (done, idle and stopped too), in the tracker's order. There is no quiet line: it folded the done, idle and stopped workers into chips until the user removed it on 2026-12-11. The page scrolls (`ListScrollView`); the rows and the pane fade at the top too while rows lie above (`fadesTopWhileScrolled`), as well as at the bottom. The list's direct children
  are `DashboardPage.entries` (`DashboardRowEntry`), each drawing its slice of its group's panel, so the cursor's row can be scrolled to. A line's own
  click is off (`allowsHitTesting(false)`). Shells are not listed, and a worker whose master is gone is dropped (`DashboardModel.build`).
  **Replaced rules** (the v6 design replaces the 2026-12-10 "List E" grid: none of these applies any more): there is no PR count chip column (a row draws a line for each pull request, below; **a narrow list brings the count chips back in the header and drops the column**, *The narrow list* below), no worker-count cell in the grid (the count moved into a master's header line), no hairline between worker rows (the page draws none), no 230 worker plate (a worker's header line carries its title, model and effort), and no Item Section cell a narrow list gives up. A master's message is as it was (4 lines, upright when the turn-end reply, italic and dimmer when mid-turn or the narration fallback).
  *Decided 2026-12-10, still true*: the selected group's rows draw as the others do, with every row the same whether or not its group is selected; a collapse made the list jump as the cursor moved. The selection shows through the lit group panel and the cursor's outline alone (`groupLit`, `isCursor`), so a selection change
  redraws only those marks and changes no row's size. The pane still lists the selected group's pull requests, with their session names. What a row draws never moves with the lit group panel (the panel is only a background).
  A row takes only `DashboardRow.Drawn`, and a row redraws only when what it draws changes (`DashboardRow.drawsSameAs`, `DashboardRowEntry.drawsSameAs`): its pull request lines are in `Drawn`, so a new title, state or CI redraws the row, and a change only the pane's list shows (review, diff counts) does not.
  - *The shape of every row, master or worker* (`DashboardRowView`): a **header line** over a **body**. The header line runs the session's facts, a rule (`lineSoftSubtle`, 1 high) and the **Item Section**, with 10 between each; the body is the portrait at the left, the text column 10 right of it and the **pull request column** at the right edge. A worker's row stands `DashboardPageGeometry.workerIndent` (25) in from a master's left edge, header and body both; the Item Section and the pull request column stay at the page's right edge, so they line up down the list. The header is `masterHeaderHeight` (20, the title is a size up) or `workerHeaderHeight` (15) high and 10 (`headerToBody`) over the body. The row's height is the tallest of the portrait, the text column and the pull request column. *The group's panel* (`DashboardPanelSlice`, lit group only): `panel` fill, a 1 `lineSoftSubtle` border, radius 10 (`DashboardLayout.groupRadius`; `Token.Radius` has no 10), 10 of padding round the rows (`rowPadding`), which is also the gap between the rows of a group; between one group and the next stands `DashboardLayout.groupGap` (10, `Space.item`) of empty room outside every panel (decided 2026-12-14: the first row of each group but the page's first carries it above its slice (`DashboardRowView.topGap`), so a lit panel stands 10 clear of its neighbours and the text of two unlit groups is 10 + 10 + 10 apart; it was edge to edge before, 20 apart). An unlit group has the same 10 round its rows. Each row slice carries the padding above it (the group's top edge, or the gap to the row before); the group's last item also carries the padding under it. The cursor and hover outline are the group panel's own shape (decided 2026-12-14): `rowOutline` (= `rowPadding`, 10) outside the row's content, radius `groupRadius` (10), a 1 stroke, as the panel's border. Rows of a group are only 10 apart, so the outline of a row meets its neighbours' content boxes in the gap, and in a lit group it lies over their opaque panel slices; the row with the cursor or the pointer is therefore raised above its neighbours (`.zIndex(1)` in `DashboardRowView`, which tracks the pointer itself; its group gap is the row's `topGap` input so the raise is on the list's own child). At a group's edge (a master's top and sides, the last worker's sides and bottom) the outline lands on the panel's border, so the hover there reads only as that border brightening to `line`.
  - *The header's facts* (decided 2026-12-11; Core `DashboardHeaderFacts`, tested; `DashboardRowView.facts`): the title comes first and truncates at its tail only when it alone does not fit. Every other fact is drawn **whole or left out**, never cut, never a sliver: a master's project and its worker count, a worker's model and effort. A short header gives up a master's project before its count and a worker's effort before its model, and never shows a fact while one ranked above it is left out. The view tries the variants fullest first (`ViewThatFits`, each with its facts at their natural widths) and takes the first whose whole line fits beside the chips and the Item Section; the last is the title alone.
  - *A master's row*: the portrait (`TrackerPortraitOnly`, 50 across, with the agent badge) and, 10 to its right, the message (`TrackerSession.lastMessage`, else `narration`) as plain text (`DashboardPlainText`), upright in the selected text grey (`AppPalette.text`, as the title; `AppFonts.dashboardChat`) when it is the turn-end reply (`DashboardRow.messageIsFinal`, from `last_message.final`), italic and in the dimmer grey (`AppFonts.dashboardMessage`, `AppPalette.dim`) when it is a mid-turn message or the narration fallback, clamped to `DashboardModel.masterLineLimit` (4) lines. The message starts at the body's top, level with the portrait's. Its header line is `Title · Project · [people glyph] n`: the title bold and a size up (`AppFonts.dashboardTitle`), the project in its colour, the count of the group's workers with the people glyph (a path like the clock; with no workers the second dot, the glyph and the count are left out), the small diamonds (`DashboardHeaderDot`) 10 from each item, then the rule. The ring and compass diamonds draw about 3.5 past the portrait's frame. The master's disc and ring are the old selected-session panel's (`TrackerPlateDesign.panelPortrait`); the status ring is the plates' (`TrackerPortraitStatus`) but sits `TrackerPlateDesign.panelStatusInset` (1) further in (decided 2026-12-14): the panel's ornaments are drawn over the ring and put a rim in the frame's line colour from about r 31 of the 35, which left a ring at the plates' place only 0.75 of its 2 points to show (a hairline, the working arc hardly seen); at the inset the ring shows in full against the rim and the frame is untouched. The master's ring is also wider than the plates' (`TrackerPlateDesign.panelRingWidth`, 3 where they show 2; decided 2026-12-14): the list draws the portrait at 50 of its 70, so 2 showed as 1.4, thinner than a worker's 2 at its 40 (scale 1); 3 shows 2.1 at 50 and 3 at the pane's 70, and runs r 28 to 31 of 35, clear of the rim (`TrackerPortraitStatusGeometry.ringWidth` is per geometry, default 2, and the inner edge keeps its pixel-phase trim). The tracker's plates and the workers' discs keep their ring where it was (no such rim covers it). **The age clock is the session's age**: from its creation (`TrackerSession.createdAt`, the row's `health.created_at`), not from its last message; nothing shows for a row that carries none.
  - *A worker that needs a full row*: its portrait (40, scaled from the worker plate's disc with its ring and status arc, and its agent badge) and, 10 to its right, its newest Worker Log feed entries in the Worker Log's own vocabulary with no worker-name lead (from the lines the Action filter lets through, below). Its header line is `worker-title · model · effort` in plain text: the title in the body grey `AppPalette.muted` (`AppFonts.trackerTitle`), the model and effort dimmer (`textMeta`, `AppFonts.dashboardChat`) with a small diamond between them (`DashboardRuntimeLine`, only the model gives way when short of room, cut in its middle), the first diamond 10 off the title. No model pill, no plate. The health bar's score is the worker's `healthScore`.
  - *The Item Section* (`DashboardItemSection`, Core `DashboardGrid`; `Dashboard Item Section.svg`): at the right end of **every** header line, 470 wide: three cells 150 each, 10 apart, at one x on every row. **State** (`[Working](01h30m)`, the state tag with the turn's time in the Worker Log's format, then 10, then a rule filling the rest of the cell), **age** (clock glyph 12, `2d 3h 40m`, then 10 and a rule filling the rest), **health** (150 by 10, ten pips, radius 2 outer and 1 a pip; an empty well with no score; `DashboardHeaderHealthBar`; decided 2026-12-10, the user's call, it is the rightmost thing in every row). The rule runs from the end of each cell's content to the cell's end, whatever the tag's length (the user's fix, 2026-12-11: "the line does not extend to the time"); the cell clips a tag longer than itself (`stopped - continue`). An empty age (no creation time) leaves its rule filling the cell. **The widths are the floor; the font in use can only widen them** (2026-12-11, "size from font": `DashboardFontFit.apply()` measures `[Working](00h00m)` and `2d 23h 59m` at launch in the resolved font and hands them to `DashboardGrid.fit`, which takes the larger of 150 and the measure plus the 10 to the rule rounded up to 5, so JetBrains Mono and the system mono give 150 and a wider font never clips; the health bar is a drawn bar and keeps 150; the self-tests pin the system mono so every machine measures alike). The section is as wide as the pull request column (`DashboardGrid.sectionWidth`). Nothing drops: the three cells never give way to a narrow list (the pull request column does, below).
  - *The pull request column* (`DashboardPullRequestColumnView`, Core `DashboardPullRequestColumn`, tested; `Dashboard List Pull Request Item.svg`): `sectionWidth` wide under the Item Section (it starts at the state cell's x), always reserved so the text column beside it ends at one x on every row, and `textToPullRequests` (5) from the text column, which makes 10 to the first line's icon. One line for each pull request the row's session watches: a pull request shows once, on the row of the session that watches it (below), so a master's column holds its own watches and a worker's its own, not the group's. A line is 20 high with 5 of padding inside a hover box: the git state icon (10: the Watcher's icons and colours, open, draft, conflicting for a conflicting open or draft one, merged), 5, `#97612 title` in 11pt `textBody` cut at its tail, 10, then the CI icon (10: a check in `gitGreen` passing, a cross in `gitRed` failing, an empty ring in `gitAmber` running) and 5 on the word `CI` in `line` grey. A pull request with no CI has no mark, and its mark's room is kept so every title in a column ends at one x. Closed pull requests, inaccessible ones and ones the daemon has not polled yet are not drawn. At most `DashboardPullRequestColumn.lineLimit` (5) lines: with more pull requests the first four draw and the fifth line reads `+n more` (n the pull requests past the fourth) in `muted`, under the titles. The lines are in the Watcher's order (open first, newest update first). Hover is the standard look (`stateRow`, a 1 `line` outline) and a click opens the pull request in the browser (the lines take their own hits over the row's click target); the lines are not stops of the cursor, so j/k are unchanged.
  - *The narrow list* (decided 2026-12-11, the user's call: back to the old way): while the list is too narrow to keep the pull request column, **the column drops out of every row** (the text column takes its room) and each row's header strip draws its **pull request count chips** between the rule and the Item Section (`DashboardPullRequestChipsView`, Core `DashboardPullRequestChips`, tested): the Watcher's icon (10) and a count, 5 apart, open (`gitGreen`), draft (`controlBorder`), conflicts (`gitRed` ring) and merged (`gitMerged`), 10 between chips, `9+` past nine, a zero left out, then `CI n` (`CI` in `gitRed`, the count in `text`) for the pull requests whose CI is failing. The chips take their own width, the rule running up to them (10 either side); a row with none draws none. Each row counts the pull requests its column would list (`DashboardRow.pullRequestChips`: the ones its session watches itself, a master's own and a worker's own; decided 2026-12-11, so a pull request never counts on two rows) by the daemon's rule: a conflicting open or draft one counts only under conflicts, a closed one nowhere; `CI n` counts those with failing CI. **When** is Core's (`DashboardPageGeometry.pullRequestColumnShown(listWidth:)`, the same answer for every row so the columns stay aligned): the column stays while a master's message and a worker's log both keep their 200 floors beside it (`pullRequestColumnMinListWidth`, 810: a worker's is the tighter) and drops below. A 1962 page with the sidebar and the pane has a 1002 list and keeps the column; with the sidebar it drops under a 1770 page, without it under a 1510 page (1690 and 1430 with the old 560 pane). The text widths (`masterMessageWidth`, `workerLogWidth`, the worker's log wrap) follow the same switch.
  - *Every worker reads its lines* (decided 2026-12-11): the store reads each worker's newest feed entries whatever its status (a done or idle worker's too), through the same bounded cache as before (`DashboardWorkerLinesCache`, `DashboardModel.workerEntryLimit` entries), and a done worker's row is a working one's with its own state tag.
  - *A worker's log column* (`DashboardRowView.textColumn`, rule in Core `DashboardModel.workerTextLines(from:naturalLines:)`). An entry wraps onto at most
    `workerEntryLineLimit` (2) lines, hanging under the text after the time (`WorkerChatLineStyle.dashboard`'s `hangsWrap`), then ends in an ellipsis. A row
    shows at most `workerEntryLimit` (3) entries and `textLineBudget` (4) lines in all. The budget goes **newest first**: each entry takes the
    lines it needs (up to 2, measured), an entry that would pass the budget is cut to the lines left (one at least) and the older entries after
    it are dropped; the entries draw oldest first, 5 apart (`WorkerChatLineStyle.itemGap`, plus the pitch's 1). *Decided 2026-12-09*: the user set the 2-line wrap;
    the 4-line total and the 3 entries are the master's call and may change (`DashboardModel` constants). The row's `lines` hold those entries and the row
    stays `Equatable` on what it draws. The entry's lines are counted by `DashboardLineMeasure`
    (TextKit, at the entry's own fonts; a count is held by text, fonts and width in a `BoundedCache` of 2000 that starts over when full) over the column's width after the time, which the row is handed (`textWidth`, an input of its `Equatable`): the page works
    it out from its width (`DashboardLayout.listWidth(pageWidth:sidebarShown:)`, `workerTextWidth(listWidth:)`: the row less the panel's padding, the indent, the portrait, the gaps and the pull request column), so a resize redraws the rows, and a
    scroll does not. The column ends `textToPullRequests` (5) short of the pull request column.
    The speech text is the Regular face (as the dock's) in the body grey `AppPalette.muted`, as in the dock (the text ladder, decided 2026-12-14: master title and final reply `text`, worker title and speech `muted`, thinking `dim` and italic, a master's mid-turn message included); a worker's thinking line is italic (`WorkerChatSegment.Style.thinking`); macOS draws it about 1.3 times heavier than the design frame does, as it does all the page's text.
    The time is the `line` grey (the design's #444C56 is the palette's #474F59). The portrait's status ring is the plate's (an arc inside the disc's edge, as the design draws it).
  - The badge hangs past the disc's left and bottom edges into the row's padding. `TrackerPortraitOnly` composes the plate's own disc, status
    ring and outline pieces and scales the whole disc; the badge keeps its size.
- **Detail pane** (`DashboardPaneView`; Core decides in `DashboardPane`, `DashboardStore.pane`). The right column, 640 wide (`DashboardLayout.paneWidth`; widened from 480 on 2026-12-09, the chat having moved into the pane, so it gets the room, and from 560 on 2026-12-14 so the Log reads in 12pt with room to spare), in a scooped
  panel. It follows the keyboard cursor (the selection), never the pointer: a master selected shows that master, a worker that worker.
  At the top, fixed: the plate. A master's (`DashboardMasterPlate`, from the v8 Master Detail View, scale 1) is drawn by `DashboardPlateDesign`
  in points from the disc's frame: the 70 disc on the content's left edge (the badge hangs outside it, the ornaments reach 3 past its frame, so
  the plate's frame is the disc's 70 and the gap below it, 10, takes the badge), a 2-border tab (project and `qm` id in 11pt `textMeta`, one baseline),
  the body at the disc's middle out to the content's right edge, a title strip (12pt `trackerTitle`, `text`) and the 10 high health well with
  `TrackerHealthPips.flushFrames` pips in the health colour (no well pips with no score). The disc and ornaments are `TrackerPortraitOnly` at 70, whose
  artwork (`TrackerPlateDesign.panelPortrait`) has its disc at 70 so the ornaments draw at scale 1, as the list's master row draws them. The tab's
  project name is `textMeta` as the design draws it, not the project's colour (the portrait's ring and diamonds carry that). A worker's plate (`DashboardWorkerPlate`, `DashboardWorkerPlateDesign`: 45 disc, 35 high body, 19 strip, 10 bar, no id in the pane's own; the agent badge on the disc and the `TUI` badge, a terminal glyph, before the title
  while the worker is in its TUI and nothing for headless). Then a line (`stateLineHeight` 20) with the age clock, `[State](turn time)` and the
  model pill (`DashboardModelPill`). Below, scrolling together, sections with a title, a rule and a count at the right (`DashboardSectionHeader`),
  each 5 under its header, in the design's order, laid out by `DashboardPaneColumn` (a `Layout`): the sections at their natural height, then the
  Log, whose body fills what is left down to the message field (at least `logMinHeight`, 100; shorter room makes the column scroll as the pane
  always has). The Log is a scroll view of its own (below), inside the pane's:
  - a master (v10: the plate carries the turn time at its title strip's right, the stats line has no state tag, and there is no Workers section): *Pull
    Requests* (every pull request of the master and its workers, each labelled with its session's title the way the Watcher does, `PullRequestWatcherTag`, in the Dashboard style, 37 apart, 11pt; the count is the total; `DashboardGroup.allPullRequests`), then *Artifacts* (below), then *Log*, its chat with the user (`DashboardChatView`; below), else, while its conversation is not there,
    *Latest Message* in the Log's place (its time at the right; the whole message as plain paragraphs, no space before a paragraph,
    `DashboardPlainText.paragraphs`; upright or italic and dim by the same rule as the row's snippet, `DashboardPaneMessage.isFinal`; since v6 it is the Log's scrolling body, and no longer a section at its natural height, so one taller than the Log's room scrolls in it);
  - a worker: *Pull Requests*, *Artifacts*, then *Log* (its recent feed lines, up to `DashboardPane.workerLineLimit`, in the Worker Log's vocabulary and following
    the Action ticks; `WorkerChatLineView` at the Dashboard's 11pt `WorkerChatLineStyle.dashboard`, every line in full).
  **Artifacts** (v6 design, 2026-12-11; Core `DashboardPaneArtifacts`, tested; `DashboardArtifactRow`): the artifacts registered to the sessions the pane speaks for
  (`TrackerSession.artifacts`, which the snapshot already carries per session: a master's pane the master's and its workers', a worker's its own; one registered to two of them counts once), newest first by `addedAt`
  (an unreadable time last), at most `DashboardPaneArtifacts.rowLimit` (5) rows; the header's count is the total, and with none the section is left out. A row is as tall as a pull request row (37, the same text lines): the kind icon
  (`ArtifactReference.kindIcon`, the dock's own) centred in a 30 column, the title in `textBody` at x 40 and, under it, the day it was added (`ArtifactReference.addedDay`, the dock's date) in `textMeta` with the project's name at the right
  (the listed project's, else the group's). It takes no cursor; the pointer's hover look shows and a click opens the artifact in the app's viewer by the dock's path (`AppDelegate.openArtifactFromDock`: the viewer opens
  and the page leaves, as any dock command leaves it; the viewer keeps an artifact the attached session does not list). Artifacts are cheap, so they do not wait for the pane to settle.
  **The pane settles** (decided 2026-12-10, after a held j/k through the list ran slow: a move to another master built all 20 Markdown entries of the Log, about 870 of its 1,284 Mi). The cursor and the row's highlight always
  move at once, and so do the pane's cheap parts: the plate, the state line, the message field and its figure. The pull requests were measured at about a third of a key move (134 of 414 Mi for six rows), so they wait too, as ghost rows of the same height (`DashboardPullRequestSkeleton`, one pulse for the column). The Log is a skeleton
  (`DashboardLogSkeleton`, ghost `SkeletonBar`s in the Log's own shapes, breathing in `SkeletonPulse`) until the cursor has rested for `DashboardPaneSettle.delay`
  (120 ms: longer than a held key's repeat gap, 30 to 90 ms, so a held key never builds a Log it would drop). Only a **key move** waits (`DashboardCursorMove.key`: j, k, gg, G, l, h on the list, ⇧⌘J/K; the navigator's
  `lastMove` says which, `DashboardPaneSettle.settles(after:)` decides); a **jump** (a click, an Attention row, the page opening, a cursor landing again after a rebuild, any select) settles at once and cancels a settle that was waiting.
  `DashboardStore.cursorMoved` schedules the settle (`scheduleAfter`, one generation per press, so only the last counts), `settle()` runs it. While unsettled the pane is the cursor's session with no Log
  (`DashboardPane.settling`, `logPhase == .settling`) and **nothing is read** for it: the conversation and whole-message reads wait for the settle, so a held key reads nothing for the sessions it passes. The pane is always
  one session's: its plate and its Log never belong to two, so `i` (the message field) and a send target the cursor's session, which is the one the plate names (`composeSessionID`). A master's `showsChat` is true while its Log is a skeleton, so the field does not change with it.
  **A master waiting for its first conversation** shows the same skeleton (`DashboardLogPhase.awaitingConversation`: its first read is out and nothing is held, `DashboardConversationCache.isAwaiting`), not the latest message it falls back on. A conversation that is truly empty, a failed read,
  a daemon without the method and a master with entries held (a newer read in flight) are not waiting; they show what the pane has. The figure in the field needs no skeleton: until its art is decoded the slot is empty.
  **The Log fills in two steps** (`DashboardPaneLog`, Core `DashboardChatFill`). The Log opens pinned to its bottom, so the first step builds the newest entries that fill its room (heights estimated low from the text, `firstStepCount(of:room:)`: one entry more than needed at worst),
  and the older ones follow on the next run-loop turn, above them. The stack stays a plain one with exact heights. The follower (`WorkerChatBottomFollower`) is told by the Log's own `revision` and `trimCount` that the content grew above its bottom, so it pins without a glide and
  nothing on screen moves (`testDashboardChatLogFillsInTwoStepsWithoutMovingTheBottom`). The column is keyed by session, so a second step that was due for a session the cursor has left is dropped with it.
  The Log scrolls (`DashboardLogArea`: a `ListScrollView` inside the pane's own, whose column gives it the room left; one view for every phase, `DashboardPaneLog`, so it keeps its place in the tree from the skeleton on): it opens at the bottom, the
  newest entry just above the message field, with few entries leaving the room above empty, and stays pinned to the bottom as entries arrive or the
  live one is replaced (`WorkerChatBottomFollower`, the Worker Log's; no lazy stack, so wrapped heights are exact). Once the user scrolls up it holds that place
  and scrolling back to the bottom pins again. The top edge fades over `logFadeHeight` (30) while entries lie above it, the bottom over the list fade while some lie below.
  *No figure in the Log* (decided 2026-12-11: the figure stands in the message field, above; the Log's text wrapped round it for a day, #792 and #800, and that was taken out whole). The entries run the pane's full content width: a chat's are a plain stack, `chatEntrySpacing` apart, one view per entry (`DashboardChatEntryView`), a worker's `WorkerChatRows`, the latest message its paragraphs, `paneSpacing` apart, and the skeleton's bars as they were.
  Another session opens at its bottom (the pane's `.id`). Pointer and trackpad only: the pane's keys (`DashboardPaneScroller`) move the outer column. It scrolls only
  through the entries held (the conversation read's `limit`, `DashboardChat.maxItems`, 20, and the worker's `workerLineLimit`); there is no paging. The Dashboard sets
  its list rows and worker Log in 11pt (pitch 15) through `WorkerChatLineStyle`; the master's chat Log is 12pt, one step up (`AppFonts.dashboardLog`, the Worker Log dock's size; decided 2026-12-14, the user reads it most), whose Dashboard style also hangs wrapped lines under the text (after the time, not back under it) and draws the time in `line`; the Worker Log dock and the Watcher stay at 12 and wrap under the time.
  The master's message is the row's 1000-rune preview until the daemon's whole one arrives (next to *Data*).
  The chat (v8 chat design, read from its SVG at scale 1: its numbers are whole, so the frame is not scaled): oldest entry at the top, the newest at the
  bottom, 25 apart (`chatEntrySpacing`; it was 10 until 2026-12-14, when entries ran together and the agent's replies did not stand off the user's bubbles), 5 under its header (`chatHeaderGap`; the design puts the first entry 22.8 under the header's cap line, as it
  does the Workers plates, and the line's own room makes 22 here). The user's words are a bubble across the content width in the `item` fill (5 radius, 10 across
  and 5 down inside; the design draws about 6.5 down, which the 5 scale cannot) in 12pt (`AppFonts.dashboardLog`, line pitch 16, the dock's: `DashboardChatDesign.lineSpacing`
  adds the 1 the font's 15 lacks); under it, 5 down and right-aligned to the content edge, the receipt words and the time, then a 20pt dark disc holding
  the Questmaster Q (`QuestmasterEmblem`: the tracker header's emblem, fitted by its own path bounds with 5 clear on every side; the header shares its
  pieces through `QuestmasterEmblemArt`), 5 apart. The agent's reply is upright with no bubble, across the content width with the bubble's 10 inset on
  both sides (so both texts start at one x); under it, 5 down and left-aligned, a 20pt portrait disc (the master's class,
  `SessionPortraitDisc(diameter:)`) then the time, 10 apart. The last entry may be the *thinking* entry (below): the same, with its text italic in the dimmer grey
  (`AppPalette.dim`) and `Pondering...` in the time's font and grey where the time goes (v9 design; its three dots come on one at a time and clear, looping while the line shows: `DashboardThinkingDots`, Core, with the lap's period and values, drawn by `DashboardThinkingLine`, whose dots are labels whose opacity steps through a `Motion.cycle` in Core Animation, so the word and the line's width never change, and the line is its labels' own size whatever room SwiftUI offers it (`sizeThatFits`: left to default an AppKit view takes the Log's whole height, which put the centred portrait at the Log's foot, hundreds of points off the word; `testDashboardThinkingEntryKeepsItsPortraitBesideTheWord`); they run only while the line is in a window, the page shows and Reduce Motion is off, otherwise they rest on). The Worker Log filter's Thinking kind is another thing and stays. In both lines the time is centred on the avatar. Text is `textBody` grey; times 10pt in the
  `line` grey, the faintest. Each entry's text is Markdown (MarkdownUI, `DashboardChatDesign.theme`: headings scaled down, code on the `well` fill, a table across the entry's whole width with a `lineSoftSubtle` grid, a bold header row and a block gap above and below, as every block has) parsed once per text
  (`DashboardChatMarkdownCache`).
  The store holds at most `DashboardChat.maxItems` (20) entries; the Log scrolls through them (above).
  **The thinking entry** (`DashboardChat.thinking(of:full:)`) is a master's mid-turn message: its `last_message` while that is not a turn-end reply
  (`last_message.final` false, set by the backend for Claude, Codex and Pi alike: `tmux-lifecycle` `references/last-message.md`), the session is working
  or blocked (so it goes when the turn ends, and never doubles the reply, which is a conversation entry and final), and the message is from this turn
  (not before the row's `elapsed_since`, with the 2 s slack of the send match). One entry, always last (under the user's pending sends), id
  `DashboardChatItem.thinkingID`, so each later message replaces it in place and the other entries' views (equatable) do not redraw; its text is the whole message once
  the `last_message` read has it, else the row's preview. It is not the model's hidden reasoning (the `thinking` feed kind). An older daemon sends no `final`, so
  nothing is thinking there.
  A section with nothing to show is left out. PR titles end in an ellipsis. `DashboardStore.pane` is a stored value, made again when the page is rebuilt, the cursor moves, a conversation or whole message
  lands or fails, or the chat's pending sends change, and assigned only when it differs.
- **Pull request rows** (the pane's section) use `WatcherRowStyle.dashboard`, the v8 design at scale 1: rows 37 apart (no gap), 11pt
  regular text on a 16 line pitch, the `#number title` one text in `textBody` while the row rests (the look's colour under a cursor or hover), the git and
  review icons at 10 (two thirds of the 15 box the Watcher draws), 5 between the icon, the `CI` label, the divider and the counters, the author at the
  right edge in `textMeta`. The Watcher dock keeps `WatcherRowStyle.dock` (12pt, 45 high rows). The Dashboard style's first line box stands `svgTopInset` (3) under the
  row's top, so its baseline is 15 down and the section's header is 28 above the first row's ink, as the design draws it. The git and review icons and
  the divider are centred on their text line (`WatcherRow.onLine`; the design's icon centre and cap-height centre are one, 10.5 and 26.5 down the row; the divider is the
  icon's 10 tall), not hung from its top. The dock's icons are as tall as its line (15), so they stand where they did.
- **Pull requests.** A PR shows exactly once, on the row of the session that watches it (`watchers[].session_id`). With more than one
  watcher on the page it goes to the newest `added_at` (ties to the first listed). A row draws its PRs as lines (above); the pane lists the whole group's. The author shows only
  when it is not the viewer: the backend omits the viewer's own, so a missing viewer login means no authors at all.
- **Data.** `DashboardStore` (Core) keeps one `WorkerChatStore` and one `PullRequestStore` per master, so cursors, the hidden-worker
  budget, revisions and retries are the Worker Log's and the Watcher's own. Nothing is read, and the page is not rebuilt, while it is
  hidden; showing it reads what moved since. `DashboardController` (App) only runs the requests. A worker's lines come from its own
  last `WorkerChatStore.recentRecordLimit` records, so a busy sibling cannot fold into them. The per-master feed stores are `recordsOnly` (they keep
  the capped records and build none of the Worker Log's line history). Each rebuild keeps a worker's lines until its master's records or names
  (`WorkerChatStore.recordsRevision`), the Action ticks or the calendar day change, and a master's plain message until its source text does
  (`DashboardRebuildCaches`). A feed or pull-request reply that changed nothing marks nothing; replies that did share one rebuild per run-loop turn
  (`flushPendingRebuild`), while a `sync` still rebuilds at once.
  The page never reads the runtime snapshot: a row holds its status (`DashboardRow.status`, `isCompacting`) and the names its group's colour is chosen from
  (`DashboardGroupColor`; the App maps them with `TrackerRenderer.status(classification:compacting:)` and `groupColor`, which a self-test holds to the tracker's own render).
  A row compares what it draws (`DashboardRow.Drawn`), so a push that changes only a session's other fields (activity, cast, counters, the turn's clock while it is not working)
  leaves `page` and `pane` equal; the row's `session` may be older than the tracker's in those, so a reader of the change signals uses `DashboardStore.session(for:)`.
  `DashboardRowDrawnTests` lists every field of a tracker row as drawn or not. The row's `session` is internal to Core: the views take `row.drawn` (the plates, portrait,
  state tag, age clock), so a view cannot read a field that is not in `Drawn`; adding one is a step through `Drawn` and that list. A view that needs the whole session
  (a click, a store call) takes the id and resolves it with `DashboardStore.session(for:)` at use time.
- **Geometry** is `DashboardLayout`; pieces in `DashboardPieces.swift`. The design frames are the v6 set (full view, master and worker items,
  master and worker detail views); the visuals are still being polished, so change numbers in `DashboardLayout` only.
- **Summary bar** (`DashboardSummaryBar`, over the sessions list only; the pane keeps its own top). Left, display only: `N sessions` in `textMeta`
  (every master and worker on the page), then `[State](count)` for each status with at least one, in the tracker's state colours
  (`TrackerRenderer.color(for:)`) and a fixed order: Working, Done, Blocked, Needs input, Error, Idle, Stopped (`DashboardSummary`, Core,
  counts by `TrackerStatusClassifier` kind). Right: `Log:` (`textMeta`) and the Worker Log's chip while something is ticked, then the funnel.
  There is no resting chip, so with nothing ticked only the funnel shows. No title text.
- **Action filter.** The Worker Log's own control on the page: at the right of the summary bar, at the list's right end, its
  chip (`WorkerLogChip`, "Action:" and the ticked names, its x clears) and the funnel (`ChromeIconButton`, `dockFilterFunnel`), which opens
  the Worker Log's dropdown (`WorkerLogFilterPanel`) at the column's right end; a click elsewhere or leaving the page closes it. The ticks are the
  Worker Log's app-wide ones: `DashboardStore` holds the app's `WorkerChatStore` (`appLog`) and ticks through
  `WorkerChatStore.toggleAction(_:)` (no master need be attached), so a tick here shows in the Worker Log and the other way round. The
  dropdown's open state and cursor are the page's own (`DashboardStore.filterMenu`), and its keys while open are the Worker Log's (above). A worker's lines
  follow the ticks (`DashboardModel.excludedActions`): ticks narrow them to the actions they name, cut before the fold as the Worker Log
  cuts them. With none ticked everything shows, thinking included, in the rows and the pane's Log alike: the same rule as the Worker Log, with no
  special case. Thinking needs no extra read: every feed pull already asks for it (`include_thinking`).
- **The whole message** (`DashboardMessageCache` in `DashboardStore`; `DashboardController` runs it). Rows carry a 1000-rune preview of a master's latest
  message; the pane wants all of it. Socket method `last_message`, request `{session_id}`, reply `{session_id, text, at}` (text up to 32,000 runes,
  `at` RFC3339; a session that has said nothing gets only `session_id`; an unknown session is `error_code: session_not_found`). The store asks when
  the cursor lands on a master with a message and again when that row's `last_message.at` changes (`DashboardNavigator.onCursorChange` and each
  rebuild), once per message: a reply held for another `at` is not shown. While a read is pending, after one failed, or on a daemon that answers the
  unknown-method error (`unsupported`, until the page opens again), the pane shows the row's preview. Master and worker feeds, PRs and this read
  go over the socket under the contract fixtures `last_message_*.json` (`ContractFixtureTests`).
- **The conversation** (`DashboardConversationCache` in `DashboardStore`; `DashboardController` runs it). Socket method `conversation` (see `tmux-lifecycle`
  `references/conversation.md`). The store asks when the cursor lands on a master whose row has a `conversation_at` the held read was not for, and again
  whenever that changes; what is held stays while a read is out or after one failed. A daemon that answers the unknown-method error (`unsupported`) is
  not asked again until the page opens, and the latest message is read instead, as before. The latest message is read only then, or for a row with no
  conversation yet.
- **Sidebar** (`DashboardSidebarView` in `DashboardSidebarView.swift`; Core `DashboardSidebar`, `DashboardStore.sidebar`). A 240 wide (narrowed from 320 on 2026-12-09 with the pane's widening; the list's width is unchanged, so the 1400 rule holds)
  column (`DashboardLayout.sidebarWidth`) at the page's left, 20 off the list, its top level with the summary bar. Three sections (Attention and Unrated Quests only while they have rows) under the
  pane's section header (title, rule, muted count at the right), 10 apart in a plain `VStack` in a `ListScrollView` (never lazy), rows on
  the `panel` fill with the shared looks on top (the cursor's outline only while the sidebar has the keys, the hover outline under the
  pointer).
  - *Projects*: one row per listed (non-hidden) project in Settings' order (`TrackerSnapshot.projects`), 30 high: a short bar in the
    project's colour (`TrackerNameplateColor.barLightness`), its name, and at the right the live masters it holds (not workers, shells or
    stopped masters; `DashboardSidebar.make`). The count in the header is the number of projects. The rows are **filters** (decided
    2026-12-09, replacing a route to the project's Settings page): a click, or Return with the keys on it, toggles that project in or out of a set
    (decided 2026-12-14, it was one project at a time): click A and only A's masters and their workers show, then B and A's and B's show, then A again and only B's; taking
    the last project out clears the filter, so every session shows. Esc with the keys on the sidebar clears the whole set. The
    state is `DashboardStore.projectFilter`, a `Set` of project ids (Core, in memory, not saved; empty is no filter); the page (`DashboardPage.filtered(toProjects:)`), so the summary bar, the navigator's rows and the pane's
    workers all follow it. A cursor whose row the filter drops lands on the filtered list's first row (not the attached session's);
    an empty result is the list's empty icon. The filter clears when the sidebar hides (the list is never filtered invisibly); a project that leaves the
    listed ones drops out of the set, and the set clears if that leaves it empty. Every active row is the shared lasting selection (`DashboardLook.sidebarRow`, `RowLook.selected`: the `item`
    fill and bold `textSelected`); the sidebar cursor is the shell rows' (`ShellRowStyle`): a 1pt `controlBorder` outline inside the row, its fill and
    text unchanged (`RowLook.shellCursor`), and on the active row both (`shellSelectedCursor`). Attention rows' cursor is the same outline. Attention is never filtered; the Unrated Quests are.
  - *Attention*: the `NeedsYou` items, 50 high: the master's small class portrait (a 20 disc, `SessionPortraitDisc`) in a 30 ring coloured
    by kind (`AppPalette.needsYou`: the Blocked red, the gold of Working for low health), its title, and the reason under it as a
    `DashboardBracketTag` (`[Blocked]`, `[Low Health]`; the list's state tags are the same component). A master both blocked and low is one
    row, `[Blocked]`. A click selects the master in the list and the pane (`DashboardNavigator.clickSidebar` → `click`), a double click jumps. With
    nothing to show the section is left out, header and all (`DashboardSidebar.showsAttention`; decided 2026-12-11, it drew one `EmptyState` icon).
  - *Unrated Quests* (v6 design; `DashboardQuestRowView`, Core `DashboardSidebar.unrated`): the quests with **no size and no type** (`QuestItem.size` empty and `types` empty; decided 2026-12-11), under the same section header, its count the total. Rows like the project rows (30 high, panel fill): a short bar in the quest's project colour (none listed: `muted`), its title as the Quest Log shows it (`QuestLogPage.title`, one line cut at the tail) and its age at the right, one unit (`DashboardQuestAge`: `1w`, `5d`, `3h`, `40m`). Oldest created first (as the mock orders them), at most `DashboardSidebar.unratedLimit` (10) rows. Left out, header and all, when there is none (`showsUnrated`; decided 2026-12-11). **It follows the project filter** (the filtered list shows the unrated quests of every project in the set, their union, the count too; `DashboardStore.refreshSidebar` re-derives it when the filter changes, as a sync does). The rows are the last stops of the sidebar's keys (`DashboardSidebarStop.quest`); a click or Return gives `DashboardKeyAction.openQuest`, and the app opens the Quest Log on that quest (`AppDelegate.openQuestLog(revealing:)`: it clears the Quest Log's filter, `QuestLogStore.reveal` picks the All tab and selects the row). Hover and cursor are the sidebar rows' (the outline).
  - *Hides below a derived page width* (`DashboardSidebarVisibility.minPageWidth` = `DashboardPageGeometry.minPageWidthWithSidebar`, 1740 with the 240 sidebar, 640 pane and the v6 rows; decided 2026-12-09, it was a flat 1400, and re-derived 2026-12-11 for the v6 rows and again for the narrow list): the list would be narrower than its rows need with the pull request column dropped (`minListWidth`, 780). The view reports it (`DashboardStore.setSidebarShown`), and a hidden sidebar has no stops, so no key lands in it.
    The row columns share the list in Core (`DashboardPageGeometry` and `DashboardGrid`, tested): the Item Section and the pull request column are 470 wide at the row's right edge (three 150 cells, 10 apart), and the text beside it keeps a floor: a master's message 200, a worker's log 200 after its 40 time column, a master's title 150. `minListWidth` is the tightest with the column dropped, a master's header, 780: the panel's padding 20, the title's floor 150, `chipsRoom` 140 (the chips' room between their two 10 gaps; the four kinds at one digit take about 90, a `CI n` chip or a `9+` takes the rule's room, then the title's) and the section 470. The text columns need far less (a worker's log, 335). Above it the list may be narrow but whole: between 780 and 810 the rows have no column and show chips. Nothing drops below `minListWidth` (the section is fixed): the text column narrows, and the list is clipped to its own frame, so no row ever draws under the pane.
  - *Redraws*: `DashboardSidebarView` is `Equatable` (the store and navigation by identity) and reads the store itself, so the page's other
    changes do not redraw it and its changes do not redraw the list's rows. `DashboardStore.sidebar` is assigned only when it changed.
- **Needs You** (the Attention section's logic: `NeedsYou.items(sessions:)` in `DashboardNeedsYou.swift`, Core, and
  `DashboardStore.needsYou`). The live masters whose next move is the user's. Decided 2026-12-09: two kinds only, **blocked**
  and **low health**, no PRs, CI or unread replies (sessions handle those and stop if they cannot). Masters only: a blocked worker is its
  master's job (the worker-attention alert reaches the master), so workers and shells never appear; a stopped or exited master does not
  either. *Blocked* is the tracker's Blocked status (`TrackerStatusClassifier`). *Low health* is 80% or more of the budget spent
  (`NeedsYou.lowHealthSpent`, one constant, not a Setting yet), judged by the plate's own pips (`TrackerHealthPips.filled(score:)`, the
  score 1 fresh to 0 hand off): the last two of the ten pips or fewer left. No score, no item. Nothing is stored or dismissed: an item
  goes when its condition does.
  - **One item per master.** `NeedsYouItem` is `{sessionID, kind: blocked | lowHealth, since: Date?, healthRemaining: Double?}`. A master
    both blocked and low is one item: `kind` blocked (the main reason), with `healthRemaining` set so the row shows both;
    `healthRemaining` is set for every low-health master and nil otherwise.
  - **`since`.** Blocked: the row's `elapsed_since`, which the daemon sets to the last recorded event while the state is not working, so it is
    when the block began unless the session recorded something since (the wire row has no `blocked_since`). Low health: nil, since the score is
    recomputed at each snapshot and the crossing is not recorded.
  - **Order.** Blocked before low health; blocked longest-waiting first (no time last); low health least left first; ties by session id.
  - **Store.** `DashboardStore.sync` derives the list on every runtime update (hidden page too) and assigns it only when it changed, so a view
    of it redraws on a real change and the rows, which read `page`, do not.
