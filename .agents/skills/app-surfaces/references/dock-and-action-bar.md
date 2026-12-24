# Dock and action bar

- View → Zen Mode (⌥⌘Z) gives the terminal the full window. It hides the tracker, action bar, right dock and
  floating Return to Master button. Toggling it off restores the normal layout and its focus.
- In the artifact list and viewer, `y` copies the artifact ID and `Y` copies the file path. Marked rows take precedence
  over the cursor, and multiple values copy one per line in list order.
- A right-click on an artifact in the list offers its keys (`RowMenu.dockArtifact`): Open Artifact, Open Externally, Copy Artifact ID,
  Copy Path, Select or Deselect, Delete Artifact…. On a marked row, copy and delete act on every marked one and say how many; on any other they
  act on that row alone.

- Watcher and Worker Log start open in the first window layout, while startup resolves its session; no opening
  transition runs before the window appears. After startup, both panels hide if no session is attached, keeping their state.
- Dock titles (Artifacts, Worker Log, Watcher, an open artifact) are `PanelTitle`, the one title every dock and modal uses:
  title case in `accent`, 14pt bold (`AppFonts.panelTitle`), across the top bar. The bar is 40 high (`ShellMetrics.dockTopBarHeight`)
  and its icons centre 20 down. The title's baseline is derived, not set: its text frame ends `Space.item` above the
  bar's bottom edge (`PanelHeaderMetrics.titleBaseline`, 25.8 in JetBrains Mono 14). So the cap band sits off the bar's
  centre by the font's descent: 0.7pt low in JetBrains Mono 14, 2pt low in the system mono, which keeps the 10pt gap in each.
  Everything under the title is the
  shared header rhythm (`SharedUI/PanelHeader.swift`): an element under the title sits on the bar's bottom edge, 10
  under the text frame; the panel's content sits 20 under its last element, or 10 under the bar when only the title is
  over it (`PanelHeaderMetrics.bodyTopInset`). An open artifact's title sits between its back arrow and its actions, and a long one truncates at the tail. The bar
  ignores the titlebar's safe area, so the top dock's title sits where it does with no titlebar.
  While a refresh the user asked for (`r`) is under way, Watcher's
  bar shows the working spinner (`SpinnerRingView`, `WorkingSpinner.period`) on the icon line, `Space.item` past the
  title's end, a chip's size; the title stays put. Core decides it (`PullRequestStore.isRefreshing`): from the key to the
  daemon's reply (`pr.refresh` with `wait`), for at least one turn and never past 30s; a second `r` meanwhile sends
  nothing, and the daemon's background polls never show it. It is Core Animation only, runs only while on screen, and
  holds still and full under Reduce Motion. When the refresh ends the spinner goes. No hint or footer text.
- The action bar is a header over the terminal column (`Main Chat Header.svg`): a scooped
  panel (`ActionBarMetrics.height`, `scoopRadius`), its top level with the tracker's and the dock's (`sideCardInset` down), `Space.section` from the
  tracker's plates and the dock, or from the window's edges when they're hidden, with the terminal's text starting
  `Space.section` under it. `ShellSplitLayoutPlanner` gives its frame (`headerFrame`) and `MainSplitView` lays it out
  and animates it with the panes. Its buttons sit centred (`ActionBarMetrics.buttonSize`, `buttonInset`) and `endInset` in from
  its ends: the tracker toggle and the page switch at the leading end; New Session, Quest Log, New Quest (opens the same modal as ⌘T)
  and Settings, then Artifacts, Worker Log and Watcher at the trailing end, `buttonSeam` apart in a group and `groupGap`
  between the groups; caffeinate `toggleGap` past them. **The buttons depend on the page** (decided 2026-12-14; Core `HeaderButtons.on`, tested): while the Battle Report shows the header carries only
  what works on it: the page switch, the tally, New Session, Quest Log, New Quest, Settings, the sidebar's toggle (`AppIcon.leftPanel`, ⌘\; raised while the sidebar shows), Artifacts, the terminal column's toggle (`AppIcon.terminalPanel`, ⇧⌘S; raised while the column shows), the right column's toggle (`AppIcon.rightPanel`, ⇧⌘I) and caffeinate. The tracker toggle (leading end),
  Worker Log and Watcher are gone and come back in the terminal view. Artifacts there is the column's Artifacts panel (raised while the column shows it), not the dock's. A button that leaves or arrives
  fades over `standard`, and what stays and moves over (the page switch to the leading end, the groups) travels on the Snappy easing over the same step, as the page switch's pill does; Reduce Motion
  skips both. The labelled form's room (`ActionBarMetrics.contentBesideSwitch(on:)`) is per page: the page has no tracker toggle, and its trailing group is Sidebar, Artifacts, Terminal, Right column. A button and its chord never disagree: a
  chord of a covered surface (⇧⌘W, ⇧⌘R, ⇧⌘[, ⇧⌘], the dock width chords) does nothing on the page and its menu item is disabled (`PageChordPolicy`). ⌘\ is "the left panel" on both pages (decided 2026-12-23): the tracker in the terminal view, the sidebar on the page, where the View menu's Toggle Tracker item is enabled and does that. Its glyphs are `AppIcon`s, 25pt (`ActionBarMetrics.iconSide`). A raised button (its look is active or
  on: the tracker shown, a dock panel shown, caffeinate on) is an `item` tile with a `line` border and draws the filled drawing;
  a recessed one is a `well` tile with a `lineSoftSubtle` border and the line drawing. The caffeinate toggle's icon is the one
  gold (`accent`) while it is on, and it takes the on look (`OnLook`: the brass glow inside its border, with the working spinner turning round it). Under the pointer the border steps up one rung, and a recessed button's icon lights to
  `textSelected`; the states are in `interaction-states.md`.
  Its empty space drags the window. Toasts sit `Space.section` above the
  window's bottom edge.
- **The page switch** (decided 2026-12-14, the user's pick H4; `ActionBarPageSwitch`, Core `HeaderPageSwitch`, tested) replaces the Battle Report button, after the
  tracker toggle (`toggleGap`), in both views: a capsule as high as a button (`ActionBarMetrics.switchHeight`, 30) on the `well` fill and a `lineSoftSubtle`
  hairline, the two pages in it as segments, and the selected page's pill (the raised look: `item` fill, `line` border) under it. The labelled form shows
  `Terminal` and `Battle Report` in `AppFonts.chat`, each `switchLabelPadding` (15) in from its segment's edge, so the segments differ in width and the pill
  changes width as it slides; the selected name is `textSelected` and bold, the other `textMeta`, lit to `textSelected` under the pointer. The pill slides
  once on selection, over `standard` on the Snappy easing (`Motion.snappyAnimation`; nothing under Reduce Motion). A click on the page already showing
  does nothing, a click on the other is the ⇧⌘B toggle, which runs the page transition (`dashboard.md`: a fade with slides; the pill slide rides the same 150 ms). **The width threshold comes from the content, not a guess:** the App measures the two names in the font in use
  and Core takes the labelled form when the header is at least `ActionBarMetrics.contentBesideSwitch(on:)` (the end insets, the page's leading toggle and trailing buttons
  and the gaps; the Terminal's is 385, the Battle Report's 366) plus the labelled switch wide, else the **icon form**: the same capsule with a glyph a segment (the terminal glyph `discShellTerminal` and
  `dashboardPage`, `switchIconSegment` 30 wide each, `iconSide` 25), the pill a circle sliding one segment. At 1962 with the tracker and dock open the
  header is 952 wide and labelled; at 1440, 430 (icons); at the 1050 minimum, 340, icons. The tooltips are `Show Terminal` and `Show Battle Report` with the ⇧⌘B glyph.
- **The tally in the header** (`ActionBarTally`, Core `HeaderTally`, tested): while the Battle Report shows, the room between the switch and the trailing buttons carries the
  page's session tally (`DashboardSummary`; it left the page's summary bar). The header reads it from the Dashboard store (`ActionBarModel.dashboard`), so it
  follows the page's own updates. Forms, fullest first, the first that fits whole being drawn (`ViewThatFits`; a fact is whole or left out): `N sessions` and each
  `[State](count)` in the state's colour; the total and a coloured dot (8) and the count for each state (the labels go); the dots without the total; then fewer states,
  dropped from the end of the order (Stopped, Idle, Error, …, so Blocked and Needs input outlast the quiet ones); nothing when not even one fits. A dot's state is
  its colour and its accessibility label. The tally takes no clicks (the header's drag area under it moves the window).
- Scoops are stepped (`ScoopedRectangle`): a 5pt square step at each end of the scoop, its arc centred on the step's inner
  corner. The action bar header and the tracker banner step 3 at their 13pt scoop (`ActionBarMetrics.scoopStep`); the
  cards keep the plain scoop. The artifact column has no inset of its own: its filter and rows sit `PanelMetrics.contentInset`
  (20) in on both sides, and a row's delete-mark gutter is the leading one, so the marks sit in the panel's margin. The list
  ends one margin above the bottom edge, where the bottom corners' scoop reaches the margin, so its last card clears the scoop.
  The toast is a scooped panel too, with its own scoop (`ToastBanner.scoopRadius` 10, `scoopStep` 2), an `item` fill and a `controlBorder` border.
- The Artifacts' Session/All tabs are text tabs (`TextTabRow`, as the Worker Log's and the Quest Log's), the first thing in
  the header (`ArtifactDockView.artifactSelector`). The row is centred on the panel and sits on the top bar's bottom edge,
  `Space.item` (10) under the title's text frame (`PanelHeaderMetrics.elementGap`); its box is `TextTabMetrics.height`
  (25), with the label's baseline 17 down, and each diamond sits `TextTabMetrics.separatorGap` (`Space.item`, 10) from the
  tabs either side. The filter (All only) sits `Space.item` (10) under the tabs, and the first card sits
  `PanelHeaderMetrics.contentGap` (`Space.section`, 20) under the filter, or under the tabs in Session. A narrow
  dock scrolls its tabs sideways with fades, as the Worker Log's do. The mock draws the filter under Session too; the dock
  shows it under All only (the user's decision).
- The dock is two stacked scooped panels, `DockColumnLayout.panelGap` apart: Watcher on top at the fixed
  `DockColumnLayout.watcherHeight`, and
  under it the artifacts or the Worker Log. Each has its own title and close button, and either shows alone
  (it then fills the dock). **The dock is as wide as the Battle Report's right column**, 640 (`DockWidthPreference.panelWidth`, which is
  `DashboardPageGeometry.paneWidth`; decided 2026-12-24, the user; it was 20% of the window), narrower only where the terminal would fall under its
  minimum of 360. An open artifact takes the viewer's own width, never under the panels'. `DockState` keeps their visibility app-wide; ⇧⌘K and ⇧⌘J move the keys between them (all
  navigation is ⇧⌘). An open modal owns ⇧⌘H/J/K/L: J/K move its vertical cursor or field, and H/L move a horizontal
  choice when it has one; otherwise they do nothing inside the modal. With no modal, H/L focus shell regions and J/K
  are the dock's own only while the dock has the keys and both panels show (`NavigationStore.commandChordRoute`, which
  uses `dockPanelKeyRoute`; pressing the focused panel's key does nothing). From the terminal or tracker, or in a dock
  with one panel, J/K pass through to the focused responder, so Ghostty receives its own ⇧⌘J binding
  (`write_screen_file:paste`); the View menu items are enabled only for the dock route. With no modal, ⇧⌘R toggles
  Watcher from the monitor before the terminal; while a modal is drawn, app shortcuts are consumed or disabled,
  except text editing, Quit and modal commands the top modal accepts (the Quest Log permits its toggle and New Quest as
  a child). The dock and its panels appear and go at once (decided 2026-12-24, the user; `app-ui` `references/motion.md`), and the
  other panel takes its size in the same layout pass, also when the dock opens or hides by itself (a new artifact, the
  session going away).
