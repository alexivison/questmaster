# Dashboard (the Battle Report)

The user sees this page as **Battle Report**: the View menu item (`Keymap.Command.toggleDashboard`) and the header button's tooltip. Code names stay Dashboard.

A full-window page the user toggles to, for watching every master and its workers at once: a list of groups at the left and a detail
pane at the right. Not a region: the page keeps its own keyboard state (below).

- **Toggle.** The header's Dashboard button (leading end, after the tracker toggle) and `Keymap.Command.toggleDashboard` (⇧⌘B, as the other surface toggles are ⇧⌘ and a letter; no other ⇧⌘B in `Keymap` or the
  menus; View menu, and a `CommandKeyActions` entry because the terminal eats the chord). `NavigationStore.isDashboardMode` is a mode flag like Zen
  Mode: `focusedRegion` reads `.terminal`, the native-control moves step aside, the four navigation chords become the page's own
  (`CommandChordRoute.dashboard`, Keys below), and the page and Zen Mode exclude each other. The page does not change `AppNavigationState`, so toggling back restores the layout and the focused region exactly.
- **Layout.** `MainSplitView` keeps the tracker, terminal and dock at their own frames and covers them with the page: the page's frame is
  the planner's terminal frame for a window with no tracker and no dock, and the header takes that plan's full width. The terminal is not
  resized, so tmux does not reflow. The tracker and the dock are hidden while it shows.
- **Leaving.** Only the user leaves: Esc, the toggle, Focus Terminal, a dock command (which also shows that dock), the tracker
  toggle (which only leaves; the tracker stays as it was), or a session switch (`attachSession`, so a row's jump and the session chords).
  `NavigationStore.focus` does not leave: the terminal asks for focus by itself (its click monitor fires for any click inside its
  bounds, which the page covers; and after a session attaches), and that must not close the page.
- **Keys.** The page takes the keys while it shows (`DashboardHostingView.keyDown`); every plain press goes to `DashboardNavigator.handle`
  (Core, `DashboardStore.navigator`) and is always taken, so none reaches the terminal. Two areas, drawn as regions and dock panels are:
  the sessions list, and the right column, a stack of panels top to bottom (`DashboardArea.column`, today the detail pane alone). The
  list has the keys when the page opens (`DashboardNavigator.open`), with the cursor on the attached session's row (a worker's too),
  else the first row; a rebuild keeps the cursor on its row while it is listed, else it lands again.
  - *Between areas*, the terminal view's chords (no new commands): ⇧⌘H the list, ⇧⌘L the column (the panel that had the keys last),
    ⇧⌘K and ⇧⌘J the column's top and bottom panel, from anywhere on the page (`moveArea`; `CommandChordRoute.dashboard`; the key
    monitor, the menu items and `AppDelegate.moveDashboardArea`). Both land on the pane while it is alone. A focused pane lifts its
    frame (`OutlineLook.frame`), as a focused dock panel does. The pane has no keys of its own yet (a press there is taken).
  - *Sessions list*: the shared list keys (`ListCapabilities`'s base, plus Return): j/k and the arrows move over every row, masters and
    workers, in page order, and wrap at the ends like the tracker; `gg` and `G` go to the first and last row; Return and keypad Enter
    jump to the cursor row exactly as a double click does (`attachSession`). The list scrolls the cursor into view (the rows are the lazy
    stack's own children). Page and half-page keys are not taken (the tracker takes none either).
  - *Filter*: `f` (the Worker Log's `toggleFilterMenu` key; nothing in the list keys takes it) from the sessions list opens or closes the Action
    filter menu (`DashboardStore.handle`); Esc closes an open menu before it would leave the page.
  - *Anywhere*: Esc leaves the page (unchanged; the user will decide later). There is no `/` and no quest key: quests live in the Quest Log modal.
  - Not bound on purpose: opening a row's pull request from the keyboard. The detail pane is meant to own the PR keys.
  - The cursor and the pointer are independent: hover moves no cursor. A click selects (below).
- **Click model** (`DashboardNavigator.click(_:count:)`, Core). The first click on a session's row selects it at once: the keyboard cursor moves
  there, so the pane follows, and the sessions list takes the keys if it had not. The second click of a double click jumps (the same
  `attachSession` path as Return). The two gestures run together (`onTapGesture` and a simultaneous `TapGesture(count: 2)`), so selecting
  never waits out the double-click interval. They sit on a layer under the row's content, so a click on a PR opens the PR and neither
  selects nor jumps. A click on a worker plate in the pane's Workers section selects that worker's row, as a row click does.
- **Watch-only.** The one action is the jump: a double click on a row, or Return, calls `attachSession`, which leaves the page and attaches that session. A
  headless worker takes the same path as a click on its Worker Log tag or the tracker's circle, so it switches to its TUI under the same
  rules. Replies happen in the TUI. A click on a PR opens it in the browser.
- **Looks** (`DashboardLook`, Core; the one place for both). Nothing rests lit. The cursor is a pure cursor (`RowLook.cursor`): while the
  sessions list has the keys and no modal is drawn, the cursor row takes the lighter `item` fill and its group takes the `panel` surface
  behind it (a slice per row, rounded at the group's ends); when the keys leave, both go. The pointer is the standard hover
  (`RowLook.hovered`, through `stateRow`): a 1pt `line` outline, no fill, on the row under it only. A cursor row keeps its look under the pointer.
- **Rows** (the v6 design). One group per master in the tracker's order (`TrackerShellSection.plateSessions`), the master's row first and its
  workers under it, a hairline between them. No compact or expanded mode; the page scrolls (`ListScrollView`). The rows and the pane fade at the top too while rows lie above (`fadesTopWhileScrolled`), as well as at the bottom. The list's direct children
  are the rows (`DashboardPage.entries`), each drawing its slice of its group's panel, so the cursor's row can be scrolled to. A line's own
  click is off (`allowsHitTesting(false)`). Shells are not listed, and a worker whose master is gone is dropped (`DashboardModel.build`).
  No plates, health bars or model pills in a row: health and the pill are the pane's. What a row draws never moves with the lit group panel
  (the panel is only a background), and the pull request column is one fixed width at the row's right edge, so its x is the same on every row.
  - *A master*: a header line (`Title · Project · [State](turn time)`, the project in its colour, a rule out to the right, the age clock
    `2d 3h 40m` at the far right), then its round portrait (`TrackerPortraitOnly`, 70 across) with the agent badge, its latest message
    (`TrackerSession.lastMessage`, else `narration`) as plain text (`DashboardPlainText`), clamped to 3 lines, and its pull requests.
  - *A worker*: indented by the master's portrait and a gap (so its portrait stands under the master's text), a small portrait (45) with its
    badge, a three-line meta block (name; `model · effort`, what the harness reported else what the launch asked for, `WorkerTag.runtime`;
    `[State](turn time)`), its newest Worker Log feed lines in the Worker Log's own vocabulary with no worker-name lead (at most 3 entries
    and 3 text lines in all, `DashboardModel.workerTextLines`, from the lines the Action filter lets through, below), and its pull requests.
  - *The pull requests*: at most 2 `WatcherRow`s (the first two in the Watcher's sort order, `DashboardRow.visiblePullRequests`); with more, a third
    line reads `+N more` in `textMeta`, no link and no key (`morePullRequestsLabel`). The pane lists every one. The rows have a zero side inset, as the Watcher draws them (the `CI` label stays as drawn, the author shows only
    when it is not the viewer).
  - The badge hangs past the disc's left and bottom edges into the row's padding. `TrackerPortraitOnly` composes the plate's own disc, status
    ring and outline pieces and scales the whole disc; the badge keeps its size.
- **Detail pane** (`DashboardPaneView`; Core decides in `DashboardPane`, `DashboardStore.pane`). The right column, 450 wide, in a scooped
  panel. It follows the keyboard cursor (the selection), never the pointer: a master selected shows that master, a worker that worker.
  At the top, fixed: the plate (the master's `DashboardMasterPlate`, stretched to the pane's width through `TrackerPlateDesign.topLevel(plateWidth:)`:
  portrait, project, id, title, health bar; the worker's `WorkerItemView`, with the `TUI` badge (terminal glyph) before the title while the worker is in its TUI and nothing for
  headless), then a line with the age clock, `[State](turn time)` and the model pill (`DashboardModelPill`). Below, scrolling together, sections
  with a title, a rule and a count at the right (`DashboardSectionHeader`):
  - a master: *Latest Message* (its time at the right; the whole message as plain paragraphs, not clamped, no space before a paragraph,
    `DashboardPlainText.paragraphs`), *Pull Requests* (its own, with a count) and *Workers* (a compact plate per worker: portrait, title, id, health bar; no state or model;
    a click selects the worker);
  - a worker: *Log* (its recent feed lines, up to `DashboardPane.workerLineLimit`, in the Worker Log's vocabulary and following the Action ticks)
    and *Pull Requests*.
  A section with nothing to show is left out. PR titles end in an ellipsis. `DashboardStore.revision` bumps on every rebuild so the pane redraws
  when a feed or PR read lands.
- **Pull requests.** A PR shows exactly once, on the row of the session that watches it (`watchers[].session_id`). With more than one
  watcher on the page it goes to the newest `added_at` (ties to the first listed). No PR chips anywhere else. The author shows only
  when it is not the viewer: the backend omits the viewer's own, so a missing viewer login means no authors at all.
- **Data.** `DashboardStore` (Core) keeps one `WorkerChatStore` and one `PullRequestStore` per master, so cursors, the hidden-worker
  budget, revisions and retries are the Worker Log's and the Watcher's own. Nothing is read, and the page is not rebuilt, while it is
  hidden; showing it reads what moved since. `DashboardController` (App) only runs the requests. A worker's lines come from its own
  last `WorkerChatStore.recentRecordLimit` records, so a busy sibling cannot fold into them.
- **Geometry** is `DashboardLayout`; pieces in `DashboardPieces.swift`. The design frames are the v6 set (full view, master and worker items,
  master and worker detail views); the visuals are still being polished, so change numbers in `DashboardLayout` only.
- **Summary bar** (`DashboardSummaryBar`, over the sessions list only; the pane keeps its own top). Left, display only: `N sessions` in `textMeta`
  (every master and worker on the page), then `[State](count)` for each status with at least one, in the tracker's state colours
  (`TrackerRenderer.color(for:)`) and a fixed order: Working, Done, Blocked, Needs input, Error, Idle, Stopped (`DashboardSummary`, Core,
  counts by `TrackerStatusClassifier` kind). Right: `Log:` (`textMeta`) and the Worker Log's chip while something is ticked, then the funnel.
  There is no resting chip, so with nothing ticked only the funnel shows. No title text.
- **Action filter.** The Worker Log's own control on the page: at the right of the summary bar, above the pull request column, its
  chip (`WorkerLogChip`, "Action:" and the ticked names, its x clears) and the funnel (`ChromeIconButton`, `dockFilterFunnel`), which opens
  the Worker Log's dropdown (`WorkerLogFilterPanel`) at the column's right end; a click elsewhere or leaving the page closes it. The ticks are the
  Worker Log's app-wide ones: `DashboardStore` holds the app's `WorkerChatStore` (`appLog`) and ticks through
  `WorkerChatStore.toggleAction(_:)` (no master need be attached), so a tick here shows in the Worker Log and the other way round. The
  dropdown's open state and cursor are the page's own (`DashboardStore.filterMenu`), mouse only for now (no keys for it). A worker's lines
  follow the ticks (`DashboardModel.excludedActions`): ticks narrow them to the actions they name, cut before the fold as the Worker Log
  cuts them. With none ticked everything shows, thinking included, in the rows and the pane's Log alike: the same rule as the Worker Log, with no
  special case. Thinking needs no extra read: every feed pull already asks for it (`include_thinking`).
