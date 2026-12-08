# Dashboard

A full-window page the user toggles to, for watching every master and its workers at once. Not a region: it has no cursor and no
list keys.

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
  the sessions list, and the right column, a stack of panels top to bottom (`DashboardArea.column`, today the Quest panel alone). The
  list has the keys when the page opens (`DashboardNavigator.open`), with the cursor on the attached session's row (a worker's too),
  else the first row; a rebuild keeps the cursor on its row while it is listed, else it lands again.
  - *Between areas*, the terminal view's chords (no new commands): ⇧⌘H the list, ⇧⌘L the column (the panel that had the keys last),
    ⇧⌘K and ⇧⌘J the column's top and bottom panel, from anywhere on the page (`moveArea`; `CommandChordRoute.dashboard`; the key
    monitor, the menu items and `AppDelegate.moveDashboardArea`). Both land on the Quest panel while it is alone. A focused Quest panel
    lifts its frame (`OutlineLook.frame`), as a focused dock panel does.
  - *Sessions list*: the shared list keys (`ListCapabilities`'s base, plus Return): j/k and the arrows move over every row, masters and
    workers, in page order, and wrap at the ends like the tracker; `gg` and `G` go to the first and last row; Return and keypad Enter
    jump to the cursor row exactly as a click does (`attachSession`). The list scrolls the cursor into view (the rows are the lazy
    stack's own children). Page and half-page keys are not taken (the tracker takes none either).
  - *Quest panel*: the Quest Log's own list keys on `dashboardQuestStore`: j/k (no arrows, as in the modal), `gg`, `G`, `[` and `]`
    for its project tabs, and `/`; Return and `o` open the selected quest as a click does. The modal's delete, edit, start, mark, copy
    and file-row keys (h and l) are not the panel's. Esc in the filter returns to the list (`QuestLogFilter.onLeave`).
  - *Anywhere*: `/` takes the keys to the Quest panel's filter, Esc leaves the page (unchanged; the user will decide later).
  - Not bound on purpose: opening a row's pull request from the keyboard. A detail pane on the right is meant to own the PR keys.
  - The cursor and the pointer are independent: hover moves no cursor, and a click jumps without moving it.
- **Watch-only.** The one action is the jump: a click on a row calls `attachSession`, which leaves the page and attaches that session. A
  headless worker takes the same path as a click on its Worker Log tag or the tracker's circle, so it switches to its TUI under the same
  rules. Replies happen in the TUI. A click on a PR opens it in the browser. A click on a quest opens the Quest Log (the modal, the main
  `QuestLogStore`) on that quest, with its tab on All and its filter cleared so the quest shows.
- **Looks** (`DashboardLook`, Core; the one place for both). Nothing rests lit. The cursor is a pure cursor (`RowLook.cursor`): while the
  sessions list has the keys and no modal is drawn, the cursor row takes the lighter `item` fill and its group takes the `panel` surface
  behind it (a slice per row, rounded at the group's ends); when the keys leave, both go. The pointer is the standard hover
  (`RowLook.hovered`, through `stateRow`): a 1pt `line` outline, no fill, on the row under it only. A cursor row keeps its look under the pointer.
- **Rows.** One group per master in the tracker's order (`TrackerShellSection.plateSessions`), the master's row first and its workers
  under it, a hairline between them. No compact or expanded mode; the page scrolls (`ListScrollView`). The list's direct children are
  the rows (`DashboardPage.entries`), each drawing its slice of its group's panel, so the cursor's row can be scrolled to.
  A click anywhere on a row (plate, pill, state line, text, empty space) jumps to its session; a line's own click is off
  (`allowsHitTesting(false)`), and a pull request's click wins over the row's, so it opens the PR and does not jump. Shells are not listed,
  and a worker whose master is gone is dropped (`DashboardModel.build`). Each row has three columns:
  - *The plate*: the master's plate (`DashboardMasterPlate`, the tracker's own art through `TrackerPlateText` with the snippet and time
    left out and the id in the tab) or the worker's (`WorkerItemView` with its time and id left out), then the model pill under it: the
    Worker Log worker tag's text, what the harness reported else what the launch asked for (`WorkerTag.runtime`). The pill is a capsule
    with a `lineSoftSubtle` outline and no fill; a circle (outlined the same, as tall as the capsule) at its leading end holds the muted
    line brain glyph (`settings-models-brain`, 12.5 in the 20 circle as the design draws it; at 10 it read as a plus); then `model · effort` in muted text with the dot in `textMeta`. Numbers in `DashboardLayout`.
  - *The text*: the state line (a clock and how long ago the session last spoke, `[State]`, and `(turn time)` while it works), then
    timestamped lines drawn by `WorkerChatLineView`. A master shows its latest message (`TrackerSession.lastMessage`, else
    `narration`) as plain text (`DashboardPlainText`), at most 3 lines. A worker shows its newest Worker Log feed lines in the Worker
    Log's own vocabulary, with no worker-name lead: at most 3 entries and 3 text lines in all (`DashboardModel.workerTextLines`), from the lines the Action filter lets through (below).
  - *The pull requests*: `WatcherRow`s with a zero side inset.
- **Pull requests.** A PR shows exactly once, on the row of the session that watches it (`watchers[].session_id`). With more than one
  watcher on the page it goes to the newest `added_at` (ties to the first listed). No PR chips anywhere else. The author shows only
  when it is not the viewer: the backend omits the viewer's own, so a missing viewer login means no authors at all.
- **Data.** `DashboardStore` (Core) keeps one `WorkerChatStore` and one `PullRequestStore` per master, so cursors, the hidden-worker
  budget, revisions and retries are the Worker Log's and the Watcher's own. Nothing is read, and the page is not rebuilt, while it is
  hidden; showing it reads what moved since. `DashboardController` (App) only runs the requests. A worker's lines come from its own
  last `WorkerChatStore.recentRecordLimit` records, so a busy sibling cannot fold into them.
- **Quest panel.** Fixed at the right: the Quest Log's project tabs, its `@type @size text` filter and its list (`QuestLogList`), in
  a panel of its own (`dashboardQuestStore`, `dashboardQuestFilter`; its tab and filter are not the modal's). No metadata box above it.
- **Geometry** is `DashboardLayout`; pieces in `DashboardPieces.swift`. The design frame is `dashboard-v3.png`; the visuals are still
  being polished, so change numbers in `DashboardLayout` only.
- **Action filter.** The Worker Log's own control on the page: at the top right of the sessions column, above the pull request column, its
  chip (`WorkerLogChip`, "Action:" and the ticked names, its x clears) and the funnel (`ChromeIconButton`, `dockFilterFunnel`), which opens
  the Worker Log's dropdown (`WorkerLogFilterPanel`) at the column's right end; a click elsewhere or leaving the page closes it. The ticks are the
  Worker Log's app-wide ones: `DashboardStore` holds the app's `WorkerChatStore` (`appLog`) and ticks through
  `WorkerChatStore.toggleAction(_:)` (no master need be attached), so a tick here shows in the Worker Log and the other way round. The
  dropdown's open state and cursor are the page's own (`DashboardStore.filterMenu`), mouse only for now (no keys for it). A worker's lines
  follow the ticks (`DashboardModel.excludedActions`): ticks narrow them to the actions they name, cut before the fold as the Worker Log
  cuts them. With none ticked the Worker Log shows everything, thinking included; the page keeps thinking out until Thinking is ticked
  (three lines a row would drown in it). Thinking needs no extra read: every feed pull already asks for it (`include_thinking`).
