# Dashboard

A full-window page the user toggles to, for watching every master and its workers at once. Not a region: it has no cursor and no
list keys.

- **Toggle.** The header's Dashboard button (leading end, after the tracker toggle) and `Keymap.Command.toggleDashboard` (⌥⌘1, View
  menu, and a `CommandKeyActions` entry because the terminal eats the chord). `NavigationStore.isDashboardMode` is a mode flag like Zen
  Mode: `focusedRegion` reads `.terminal`, the region chords and native-control moves step aside, and the page and Zen Mode exclude each
  other. The page does not change `AppNavigationState`, so toggling back restores the layout and the focused region exactly.
- **Layout.** `MainSplitView` keeps the tracker, terminal and dock at their own frames and covers them with the page: the page's frame is
  the planner's terminal frame for a window with no tracker and no dock, and the header takes that plan's full width. The terminal is not
  resized, so tmux does not reflow. The tracker and the dock are hidden while it shows.
- **Leaving.** Only the user leaves: Esc, the toggle, Focus Terminal, a dock command (which also shows that dock), the tracker
  toggle (which only leaves; the tracker stays as it was), or a session switch (`attachSession`, so a row's jump and the session chords).
  `NavigationStore.focus` does not leave: the terminal asks for focus by itself (its click monitor fires for any click inside its
  bounds, which the page covers; and after a session attaches), and that must not close the page. `/` goes to the Quest panel's
  filter; every other plain key is swallowed.
- **Watch-only.** The one action is the jump: a click on a row calls `attachSession`, which leaves the page and attaches that session. A
  headless worker takes the same path as a click on its Worker Log tag or the tracker's circle, so it switches to its TUI under the same
  rules. Replies happen in the TUI. A click on a PR opens it in the browser. A click on a quest opens the Quest Log (the modal, the main
  `QuestLogStore`) on that quest, with its tab on All and its filter cleared so the quest shows.
- **Rows.** One group per master in the tracker's order (`TrackerShellSection.plateSessions`), the master's row first and its workers
  under it; a group with workers sits on a panel. No compact or expanded mode; the page scrolls (`ListScrollView`). Shells are not listed,
  and a worker whose master is gone is dropped (`DashboardModel.build`). Each row has three columns:
  - *The plate*: the master's plate (`DashboardMasterPlate`, the tracker's own art through `TrackerPlateText` with the snippet and time
    left out and the id in the tab) or the worker's (`WorkerItemView` with its time and id left out), then the model pill under it: the
    Worker Log worker tag's text, what the harness reported else what the launch asked for (`WorkerTag.runtime`).
  - *The text*: the state line (a clock and how long ago the session last spoke, `[State]`, and `(turn time)` while it works), then
    timestamped lines drawn by `WorkerChatLineView`. A master shows its latest message (`TrackerSession.lastMessage`, else
    `narration`) as plain text (`DashboardPlainText`), at most 3 lines. A worker shows its newest Worker Log feed lines in the Worker
    Log's own vocabulary, with no worker-name lead: at most 3 entries and 3 text lines in all (`DashboardModel.workerTextLines`), never
    the thinking feed.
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
