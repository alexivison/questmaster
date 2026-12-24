# Worker Log

- **Which session it follows.** The log shows the *followed* session: the switch in flight (`RuntimeStore.pendingAttachedSessionID`, set when a click starts the attach), else the attached session (`RuntimeStore.followedSessionID`, Core). So a click shows the clicked master's log at once, and a failed or cancelled attach clears the pending id and returns it to the attached master's. What needs the attached terminal itself (`rememberWorkerLogJump`, the dock layout, `logAttached`) reads `currentTerminalSessionID`.

- The Worker Log's filter (`WorkerLogFilterPanel`, a use of the shared `TickMenuPanel`, which the Battle Report's View menu is the other use of: `dashboard.md`) is a dropdown of the Action
  checkbox rows on `dropdownChrome(.raised)`: it stands in front of the dock, so it is
  lighter than it (`item` fill, `line` border, radius 4.5), and its rows take the
  raised looks (`RowLook.raisedPick`). A checked box's mark takes the row's text
  colour. Ticking every box is an ordinary selection (the chip names all four
  and only its x clears it). The Action ticks are app-wide: one selection shared by
  every master, kept when the attached master changes (`WorkerChatStore`, in
  memory only, so not across restarts). The Dashboard's filter ticks the same set (`dashboard.md`). The dropdown is as tall as its rows, up to the panel's height less the room under the bar and the
  bottom reserve (`WorkerChatMetrics.inset`, or the bottom block's height and the inset under it when that block shows), and scrolls past that with the
  cursor kept in view: with Watcher above, the bottom panel is shorter
  and it scrolls sooner, never reaching behind it. The filter belongs to the
  bottom panel: its icon sits in that panel's top bar, shows only while the log
  is attached to a master and toggles the dropdown; `f` and the dropdown's keys
  work only while that panel has the keys, and the keys leaving it (to Watcher, the tracker, the terminal or a modal) close it. A click anywhere else
  on the dock, either top bar included, closes it too. Its one chip reads "Action:" in
  `textMetaHighlighted` at regular weight, then the ticked names in `textBody` **bold** (the
  current selection is what bold means), comma-separated in the dropdown's order, which is
  alphabetical (Cast, Message, Status, Thinking; `WorkerLogAction`, `WorkerLogFilter.actionSummary`), and grows with them; with nothing attached the log is
  blank, chip included. It sits on the top bar's bottom edge, `Space.item` under the title (`PanelHeaderMetrics`), and
  stays there whatever the feed is doing (first read pending or failed, empty, lines). The feed fades in under its header,
  the bar and the chip when there is one, over its `topInset` (the Quest Log's overflow mask), so lines scrolled up under
  it are never cut hard. A feed's first line sits `PanelHeaderMetrics.contentGap` (20) under the chip, or
  `PanelHeaderMetrics.bodyTopInset` (10) under the bar without one, and the fade covers that band. The feed and the
  scrolling Action dropdown also use the shared bottom fade while more rows lie below.
- The worker tag (`WorkerItemView`, `SharedUI/WorkerItem.swift`) stands in the bottom block, over the tabs, at the top of the band (below). It names the worker whose
  tab is selected, or a master's only worker, whose tabs are hidden; the All tab never shows it (`WorkerTag.resolve`, held in
  `WorkerChatStore.tag`). The feed ends where the block begins, so its lines never run under the plate. Switching workers swaps the tag at
  once: it is one view per worker, so its ring never plays the previous worker's exit or crossfade. **The tag is the shared worker item**
  (2026-12-05, replacing the earlier 50-high design; the tracker no longer draws worker plates, so the item lives in `SharedUI` for the Worker Log
  and the future dashboard): `WorkerItemView(worker:title:strip:)` takes the strip text as a parameter. `TrackerNameplateBackground` draws it from
  `WorkerPlateDesign.artwork(plateWidth:)`, the plate artwork at the log's width (only the straight runs lengthen, so the disc, corners and strips
  are the SVG's own), and `TrackerPlateTitleRow` and `TrackerPlateLine` set its text. It is `WorkerPlateDesign.height` (40, the disc's diameter)
  high: the slim plate with its raised shadow, the worker's disc overlapping its left end with the status ring (it shows only the session's status, on every plate and circle: it spins while working, holds steady when blocked, waiting for input or in error, and plays the done exit with its finish flash; it never shows a tool's cast, which only the master plate's cast bar and row do; a worker with no known class
  shows its agent's logo on it and no badge; one with a class has the agent's logo in a badge, below), the title strip and the narration strip. The title is the worker's whole title, not the capped
  name the tabs and lines draw, on the title strip, with the current turn's time right-aligned on its row: the tracker's live time
  (`TrackerElapsedTime`, counting each second on the duration clock), shown only while the worker works, so an idle, stopped, blocked or done
  worker has none. The narration strip says `model · effort` upright (`AppFonts.workerStrip`, 11, the tracker's narration size without its italic) in the title's colour (2026-12-07; it was `textMeta`) over the health pips: model and
  effort are what the harness reported (`model`, `reasoning_effort`), else what the worker was launched with (`requested_model`,
  `requested_reasoning_effort`), each on its own; with neither known the strip is bare. The model reads by its display name (Core `ModelDisplayName`: `claude-opus-5-6` is
  `Opus 5.6`): the harness's own (`model_name`, which Pi reports), tidied, else one worked out from the id's shape, never from a list. The Battle Report cards
  share it. The model fields in New Session and Settings show the name with the raw id dimmed at the right end, in their dropdown rows and at rest (the user, 2026-12-24). With a health score (`WorkerTag.healthScore`, the
  tracker row's `health`) the strip carries the plate's ten pips with the reserve pip behind the disc, as the tracker's worker strip draws them
  (`TrackerHealthPips`, `AppPalette.health`); with none it is the strip alone. Sub-agent chips are not drawn.
  **The session id** (`qm-1234567898`, `worker.id`) stands right-aligned at the strip's right end in the same font, in `textMeta`. The model line ends
  `textGap` short of it and truncates there; the id itself truncates only when the plate is narrower than the two. The accessibility label carries
  the id. **The agent badge** (`WorkerItemMetrics`, from the Worker Focus mock): a dark round badge `badgeDiameter` (20) across, the agent's logo
  at 0.6 of it, ringed in `lineSoftSubtle` as the disc and the plate are (the shared `TrackerAgentBadge`'s default; 2026-12-07, it was `line`), its left edge and its bottom edge `badgeOverhang` (5) outside the
  disc's (the mock measured 4 and 5). It hangs past the plate's frame on the left and under it, over the band's gap, and draws over the disc. A
  worker with no class has the logo on the disc and no badge.
  A worker whose row reports `mode: "tui"` (`WorkerTag.runsAsTUI`; headless, unknown and empty show nothing) also carries a TUI badge on the title
  strip (moved there from the narration strip, 2026-12-07): the `disc-shell-terminal` line icon through `AppIcon` (`WorkerItemMetrics.modeGlyphSide`,
  10), `modeGap` (5), then "TUI" in the tracker's time font, the glyph and the text both in `AppPalette.chatPossession`, the Possession teal
  (`#2bb8a3`, its own token and used for nothing else but the mode line's tag below), the label on the time's baseline. The badge shows whatever
  the worker is doing, working or not. It sits at the title strip's right end, or `textGap` short of the turn's time while the worker works; the
  title ends `TrackerPlateTextLayout.titleTimeGap` short of it (`TrackerPlateTitleRow`'s `titleEnd`) and truncates there. The narration strip
  keeps only the model line and the session id. While the worker compacts (`compacting` on its row, working or not, `TrackerCompactingOverlay.timeSlot`) the
  time slot reads "compacting" in the same font, the badge's spacing unchanged, and the disc pulses in the compacting colour (`tracker.md`).
- A compaction is two feed entries of kind `compact` (`text` `compacting`, then `compacted`, `failed` or `ended`; `reason` the trigger, `duration_ms` on
  `compacted` and `failed`), drawn as **one line** under Status, never cut: the start draws "[Compacting] auto" (the tag in the compacting violet, the muted
  note the trigger when it is `auto` or `manual`), and the end folds into that worker's open start line, which keeps its id, time and place:
  "[Compacting] auto, 41s", "[Compacting] failed, 41s" (the tag Blocked red) or "[Compacting] auto, ended" (a later event showed it was over: no success
  and no time claimed). The start stays open across the worker's other lines. An end with no start held draws the same line by itself. Like a status
  line, the start ends the worker's Cast run and orders fold. Other text drops the entry.
- A worker's switch between headless and a TUI is a feed entry of kind `mode`: its text is exactly `tui` or `headless`, and
  an optional `reason` is `jump`, `manual` or `idle` (`WorkerFeedEntry.reason`). The line is "[Possessed]" for a switch to
  the TUI and "[Released]" for a return to headless, the tag in the Possession teal (`WorkerChatSegment.Style.possession`),
  with a muted "idle" after it when `reason` is `idle` on a return (`jump` and `manual` read the same, and a reason on a
  switch to the TUI is ignored). Any other text drops the entry, as an unknown kind is dropped (the entry still decodes, so
  an older or newer backend never breaks the feed). Mode lines file under Status. The worker tab narrows them like every
  other line, and while shown they end a worker's open Cast run.
- Orders, reports, statuses, blocked calls, compactions and mode switches are all the Status box's lines (there is no Item
  box). The master's message to a worker is "[Scroll] <the message>" (epic), and the Working status that follows it is the
  turn it started, so the orders absorb it (`WorkerChatLineBuilder.build`): the next record from the same worker, when it is
  a Working status. Leading Markdown heading marks (`#`s and the space after them) are dropped from the message's first
  line. Other workers' lines in between leave the fold open; any other record from that worker (a Cast, a message, a second
  orders) closes it, and so does a Done or Blocked status or a blocked call, each of which keeps its own line. The folded
  line keeps the orders' time, position and id, and lists both records as its sources, so a trim drops them together. The
  store rebuilds lines from its records, so a Working that arrives in a later pull folds into the orders already on screen.
  Orders with no Working after them (a message folded into a running turn) still show the line, and a Working with no orders
  before it (a watcher alert, a background task, a hook) draws "[Awoken]", in the working colour: something other than orders woke
  the worker. A report is "[Tidings] <its text>" (rare tag,
  then the text in the normal message style, line breaks kept as a message's are). The two item names, Scroll and Tidings, are
  `WorkerChatLineBuilder.ordersItem` and `reportItem`. **The tag names are the user's picks** (2026-12-24): Scroll, Tidings, Rest (a
  Done), Awoken (a Working with no orders), Blocked, Ward (the guard), Compacting, Summon, Banish (a dismiss with no summon held),
  Possessed and Released. The tracker, the status filter and the CLI keep their own words (Done, Working, guard).
- **A Done takes the closing words.** A Done status absorbs the same worker's record directly before it when that record is
  a say or a message: one line, "[Rest] 7m05s · <the words>" (the tag in the done colour), which keeps the words' id, time and place. Other workers'
  records in between do not matter; a report, thinking, tool call or anything else of the worker's own stays its own line. The
  muted time is the turn's, from the worker's latest Working status (folded into orders or not) to the Done. With no Working
  held the time and the " · " are left out; with no words the line ends at the time; with neither it is "[Rest]". The folded
  line files under Status and is cut as speech is (2 lines), a bare one is never cut. So a Message-only filter hides the
  closing words with their Done.
- **A sub-agent is one line.** A summon is "[Summon] Imp" (common tag, the name in the speech style). Its dismiss folds into
  the summon with its `subagent_id`, which keeps its place and gains the muted time between the two: "[Summon] Imp 2m05s".
  Entries without an id pair as the same worker's newest summon of that name still out. A dismiss with no summon held draws
  "[Banish] Imp". Both file under Cast.
- **A summon says its task** when one is known: "[Summon] Explore · Find the callers of sortKey" while it runs, "[Summon]
  Explore 2m00s · Find the callers of sortKey" once dismissed (the time and the " ·" muted, as on a Rest line). It comes from
  the summon's own `summary`, or from a `task` entry with the same `subagent_id`, which may arrive before or after the
  summon and draws no line. The line is then cut to 1 line, as a Cast run is (`WorkerChatLineKind.summon`), and opened by a
  click. Where the task comes from: `tmux-lifecycle` `references/subagent-tasks.md`.
- **These folds are decided before the filter** (`WorkerChatPairs.folding`, over all the records), so a line reads the
  same whatever is ticked. The absorbed record draws no line, so it cuts no Cast run; the line lists what it absorbed
  as its sources. Durations read `<1s`, `41s`, `1m05s`, `1h02m` (`WorkerChatLineBuilder.durationText`) for turns, sub-agents and
  compactions alike: one style inside the log, which is not the plates' turn time.
- **A Blocked says why**: "[Blocked] <reason>", the reason in the speech style, from the status entry's `reason`: what the
  harness is waiting on, worded as the activity is ("Question: …", "Permission: …", "Notification: …", "Error: …", or a
  TUI's unopened dialog), its first line, redacted and uncut up to the entry cap. It is cut to 2 lines and opened by a
  click, as a report is (`WorkerChatLineKind.blocked`). With no reason (the harness named nothing, or an older daemon)
  the tag stands alone and is never cut.
- A worker's blocked call is a feed entry of kind `guard`: `text` the command, `reason` the guard rule. It is drawn
  "[Ward] command (rule)": the tag in the Blocked colour (`WorkerChatSegment.Style.blocked`), the command, and the rule as
  a muted note (none when the entry names no rule). It files under Status and is never cut. Like a status line, it closes
  the worker's open orders fold and Cast run, and on the All tab it cuts another worker's run as their lines do
  (`WorkerChatLineBuilder.build`). Its place in time stays true: [Bash], [Ward], [Bash], not one run with the block after
  both.
- **A run of tool calls** is one line, "[Bash](x2) [Read] <detail>": the tags, then the newest call's detail, updating in
  place. The detail is the `action` entry's `summary` without its `Word: ` prefix (`Bash:`, `Read:`, `Edit:`, `Search:`,
  `Agent:`, `Question:`; `WorkerChatLineBuilder.castDetail`, the same for Claude, Codex and Pi). The daemon writes it with
  the entry (`cmd/hook_feed_text.go`): the first line of the command or pattern without leading env assignments, or a
  file's path, relative to the session's cwd when under it; credentials redacted, 200 characters at most. An entry
  written without one carries its event's activity (60 characters, a file by its name). A Pi session still on an older
  sidecar gets a file or pattern as that sidecar's own summary cut it. There is none when the summary is empty,
  is the tool's own name, has nothing after the prefix, or the daemon sends none. The tracker's cast bar shows the tags only
  (`callLabel`).
- A worker's thinking is a feed entry of kind `thinking` (Claude's thinking blocks, Pi's thinking, Codex's reasoning
  summaries), drawn as speech: the name, then the text dim and italic (`WorkerChatSegment.Style.thinking`: `AppPalette.dim`, the chat font's italic face; `WorkerChatMetrics.font(for:chat:name:)`) with line breaks kept, and no
  verb or tag. It has its own Action box, Thinking (`WorkerChatRecord.Kind.logAction`), last in the alphabetical list, apart
  from Message: that tick shows only thinking lines, any other tick hides them, and like every box it narrows nothing while
  unticked, so with nothing ticked the log shows thinking with everything else. The worker tab narrows them like every
  other line, and while shown they end a worker's open Cast run. Thinking sits in the backend's `thinking.jsonl`, apart from the
  state log, so the app asks for it: every `worker_feed` request sends `include_thinking: true` and a `thinking_cursors`
  map (`WorkerFeedRequest`), each worker's position in that log, which the response's own `thinking_cursors` fills
  (`WorkerFeedPayload.thinkingCursors`) and the store sends back unchanged, apart from `cursors`. A backend that does not
  know the field sends no thinking and no cursor. A worker read afresh drops both cursors. Goldens:
  `worker_feed_thinking_request.json` and `worker_feed_thinking_response_envelope.json`. A worker's thinking, from Claude, Pi or Codex, moves
  `last_chat_at` and so arrives at once.
- A worker's first read (no `cursors` entry) draws on one budget the backend shares across the workers it reads that way in
  a request: the newest 400 entries for the workers in `visible_worker_ids`, the newest 150 for the rest
  (`workerfeed.InitialEntryLimit`, `InitialHiddenEntryLimit`; each worker's own tail bytes besides). Each result holds that
  worker's newest entries, and the store trims to the same caps after every merge (`maxRecords`, hidden records to
  `trimTarget`), so first reads made apart, whatever the visible set did meanwhile, merge to what one joint read gives.
  The store keeps them. It reads a worker again only when its first read can have got less than it is owed
  (`WorkerChatStore.receive`): the worker was not in the request's visible set, is visible now, and either the response's
  entries from workers outside that set reached the hidden cap (`WorkerChatStore.initialHiddenEntryLimit`, a mirror of the
  backend's), or it was read hidden and stayed hidden when merged (`hiddenInitialWorkers`; the store trims hidden records too).
  A worker read as visible that leaves the set keeps its result, trimmed as hidden. So a spawn burst reads each worker
  from the start about once (12 workers joining while each pull is in flight: 12 first reads, 1,200 entries; it was 89 and
  8,900), and twice for a worker with a long history that the backend listed before the tracker did. Keep the two constants
  in step with `internal/workerfeed`. `WorkerLogBurstReadTests` holds a fake backend that applies these budgets.
- The filter cuts the records before runs and orders are folded, so a line it hides never splits a fold
  (`WorkerChatLineBuilder.build` cuts the records `WorkerLogFilter.allows(_: WorkerChatRecord)` does not let through, after
  the pairs above are folded). With Thinking unticked
  a Cast run folds across the thinking between its calls, as it did before thinking existed; with it shown, Cast and thinking
  lines alternate in the order they happened. A worker's tab folds its calls across the other workers' lines, which cut
  them on the All tab, and a Status-only filter folds the orders and their Working even where a hidden Cast sat between
  them. A shown line's id is still `e<sequence>` of its first record, and `shownSources` maps each shown line to its records.
  The line trim does not follow the filter: it runs over the lines built from all the records (every line counts, shown or
  not, thinking included), so the history kept is the same with or without a filter, and the shown lines are then built
  from the records that survive. With nothing narrowed the shown lines are those built lines, built once.
- **A worker's own tab drops the agent logo and the name** (2026-12-07, the v3 design): every line there is that worker's, so a line is its time
  and its text, which starts where the logo stood (`WorkerChatLineStyle.textLead`), and a line's first run loses the space the name would have been
  followed by. The All tab, and a lone worker's log (no tab selected), keep the logo and the name. Core decides it (`WorkerChatLineBuilder.build`'s
  `showsNames`, off when `filter.workerID` is set, and `WorkerChatLine.showsName`); wrapped lines are unchanged.
- Each line opens with its HH:MM time in `AppPalette.chatTime` (a step dimmer than `controlBorder`, 2026-12-07), on the text's own baseline (the
  half-point lift the design gave it over the bold name is gone, so the time lines up with a worker tab's nameless text).
- Every line but speech and thinking follows one formula: one bracketed tag (a Cast line's holds several), then optionally
  a muted note, then optionally text in the speech style. **No verb** (decided 2026-12-24, the user: every line carries what
  happened, in one short vocabulary the Worker Log and the Battle Report share). Speech lines (a say or a message, plain in
  the body grey `AppPalette.muted`, a step under the bold name's `text`; thinking, dim and italic) have no tag. The lines:
  "[Scroll] text", "[Awoken]", "[Bash](x2) [Read] detail", "[Tidings] text", "[Rest] 7m05s · closing words", "[Blocked]" (the
  status tags in their status colour: `working`, `done`, `blocked`), "[Ward] pkill node
  (process-kill)", "[Compacting] auto, 41s", "[Summon] Imp 2m05s", "[Possessed]", "[Released] idle". A new kind of line takes
  a tag the same way (`WorkerChatLineBuilder.segments(for:)`).
- The Worker Log's worker tabs (`WorkerLogTabRow`) are the shared text tabs (`TextTab` and `TextTabSeparator`, `TextTabRow.swift`; v3 went back to
  them from the pills of #683): "All · Implement ABC-123 · Fix UI Bug", a diamond between each pair, pinned to the bottom of the panel,
  `WorkerLogTabMetrics.bottomInset` (15, about what the title keeps from the top edge) above its edge: All, then one tab per worker of the attached
  master in tracker order (`WorkerChatStore.workers`). The selected tab is bright and bold, as in every text tab row; All and a worker alike. A
  tab is as wide as its label and never narrower than what stands on it, the familiar or the agent stack (`WorkerLogTabLayout`, Core; the gap
  between two tabs is the separator's span, `WorkerLogTabMetrics.separatorSpan`), and its label is centred in it. The feet stand `bandGap` (5) above the row: the
  design puts them 20 above the labels' baseline, which is 3 over a row whose baseline is 17 down, snapped to the scale. One tab is
  selected (`WorkerLogFilter.workerID`, nil for All): All shows every worker's lines, a worker's tab only that worker's,
  and it ANDs with the Action ticks. The tab is kept per master (it names that master's workers; in memory only), unlike
  the Action ticks, and falls back to All when its worker goes away. Hidden while the master has fewer than two workers (All plus one tab adds nothing;
  `WorkerChatStore.showsTabs` is the one predicate for the view, the dropdown's room and the keys), and when the row
  goes away the selection falls back to All, a remembered tab included. A click selects a tab; `[` and `]` step to the previous
  and next, wrapping as the Settings tabs do (`Keymap.Action.previousTab` and `nextTab`, handled where `f` is), with the dropdown open or closed,
  and work only while the bottom panel has the keys and the row shows (otherwise they pass through). `⇧⌘[` and `⇧⌘]`
  (View menu: Previous and Next Worker Tab, `Keymap.Command.previousWorkerTab` and `nextWorkerTab`) step the same way from
  anywhere in the window, the terminal included: the key monitor (`CommandKeyActions`) takes them before Ghostty, whose
  defaults bind them to previous_tab and next_tab. They change the attached master's tab through `WorkerChatStore.moveTab(by:)`,
  the state a click or `[` changes. A press takes its step only when `WorkerChatStore.windowTabStep` gives one: the Worker Log
  is on screen (its bottom panel holds it and Zen Mode is off) and the row shows. With the log hidden, or fewer than two
  workers, the chords do nothing: the press passes on and the menu item is disabled. They show no feedback.
  **Worker actions** (2026-12-05; the tracker draws no worker row, so the actions live on the tabs): `e` (Edit Session…), `d` (Delete, with the
  tracker's confirm sheet) and `y` (copy the session ID) are the tracker's own `Keymap.Action.edit`, `delete` and `copyID`
  (`ListCapabilities.workerLogFeed`), run through the same handlers as the Session menu (`AppDelegate.runSessionAction`: the tracker's edit
  sheet through its keyboard bridge, `TrackerCommand.delete(sessionID:)` for the delete). The target is the selected tab's worker, or a master's
  only worker (whose tabs are hidden); on the All tab of several workers the press passes on (`WorkerChatStore.sessionAction(for:)`,
  `WorkerLogSessionAction`). They work only while the bottom panel has the keys, and not while the Action dropdown is open
  (`workerLogMenu` does not carry them). A right-click on a worker's tab opens a context menu with the same actions (Open Session, Edit Session…, Copy Session ID, Delete Session…; `RowMenu.session`) for that tab's worker,
  whichever tab is selected; the All tab and a tab that is leaving have no menu (`WorkerLogSessionAction.contextMenuTarget`). The delete
  plan reads every session, not the tracker's selectable rows, so deleting a worker, or a master whose worker is attached, switches the
  terminal away first (`TrackerCommandState.deletePlan(sessionID:sessions:currentTerminalSessionID:)`). Recovery never lands on a worker
  (`TrackerSelection.nextAfterDeleteTarget` considers masters and shells only, in the same order rules): attaching a headless worker switches it
  to its TUI, and the stopped pass would Continue a stopped one. With only workers left it has no target, and the terminal clears.
  The row starts at the left: a row narrower than the panel sits against `WorkerLogTabMetrics.sideInset`, so a joining worker's tab
  opens at the end and never moves the others (the text tabs elsewhere stay centred; `TabStripScroll`'s `alignment`).
  Tabs too many for the panel scroll sideways with no scroller (`TabStripScroll`, shared with the text tabs), in a view inset by
  `WorkerLogTabMetrics.sideInset` (the bottom corners' scoop radius plus `Space.item`, 35, a scoop exception to
  `PanelMetrics.contentInset`): the scoop reaches about 25 in along the row's bottom edge, so every tab, clipped or not, stays 10
  clear of it; a side with hidden tabs fades out over `TextTabMetrics.fadeWidth`, as the feed's top does, and covers the familiars
  standing on the tabs. A change of selection scrolls it to the middle. The empty state stays centred in the room above the row.
- **Familiars on the tabs.** The bottom block is a band over the tab row (`WorkerLogTabMetrics.bandGap`, 5, apart). Each worker whose
  class has a familiar stands in its band, centred over its own tab and scrolling with it, on the All tab; over All stands **the agent stack**
  (`WorkerLogAllMarker`, v3): one dark disc per agent harness that has workers under the master, each the agent's logo (`TrackerAgentBadge`, the
  badge's look in `line`, with the `raised` shadow), overlapping left to right, the leftmost in front, and that agent's worker count as a small
  number (`monoSmall`, `textBody`) centred over each disc. Which discs and in what order is Core's (`WorkerLogAgentStack.entries`, from
  `WorkerChatStore.agentStack`): a fixed order, Claude, Codex, Pi, then unknown agents together as one last disc, and only agents with at least
  one worker. Measured from `Worker Chat All Tab.png`: discs 26 across stepping 11, snapped to `markerDiameter` 25 and `markerStep` 10, then widened to 15 on the user's ask (2026-12-07) so the discs overlap less; the count's
  baseline 4 over the disc's top (`countRow` 15, `countBaseline` 11); Pi's block mark drawn at 23 (`markerPiLogoSide`) so its ink reads as large as
  the design's. The stack's height (`markerHeight`, 40) is what the band takes on All when higher than the figures. Only the All tab shows it, and a
  click selects All. The art is the familiar's small art (`Resources/Familiars/<class>/company/<size>`): 1x on a tab, 1.5x beside the tag
  (`WorkerLogSpriteSize`), drawn one backing pixel to an art pixel (`WorkerLogSprite.pixelPoints`) so it stays crisp. Each familiar plays its
  worker's pose through its own `TrackerAvatarDirector`, fed by `WorkerLogSpriteStage` (App) with the rules a worker's familiar in the
  tracker's avatar slot has. A familiar is never dimmed, whatever its status (decided 2026-12-05: done is a transient state, `DoneToIdleGrace`, 10 s then idle, so a dim for it only flickered).
  With a worker's tab selected the tabs show no familiars: that worker's stands left of the tag, at the top-left of the band, in a column
  `WorkerLogTabMetrics.familiarLeading` (25, the feed's inset plus `familiarMargin`, 5) from the panel's left edge, `familiarToPlate` (15, `Space.item` plus
  the margin) from the plate; the plate is as much shorter and keeps its right edge. The slide lands on that column's middle. **The band's
  height follows the selection** and is exactly as tall as the highest thing in it (`WorkerLogSprite.bandHeight`, Core, no rounding): on a
  worker's tab (or for a lone worker) the plate's disc (40) or the focus-size familiar beside it, whichever is higher; on All the highest
  resting familiar at the tab size (its resting box; a bubble and idle effects draw past it and do not count), or the master's marker
  (`WorkerLogTabMetrics.markerHeight`, 40) when that is higher; on All with no art no band. The feed's last line stands
  `WorkerChatMetrics.inset` (20, the feed's own bottom padding) above the feed's bottom edge, so with the band as tall as its highest thing it is
  exactly 20 from that line's bottom to that thing's top (measured in the renders). The tab row stays
  where it is, so the feed's bottom edge moves when the selection moves between All and a worker; the filter dropdown's room
  (`blockHeight(band:)`) and the feed's bottom fade follow it, and a master with a lone worker has the band and the tag but no tabs.
- **Familiars draw past the band's top** (2026-12-05). The band is as tall as the resting figures, so a bubble, idle effects or an entrance frame rise past it,
  over the feed's last lines (the layout is unchanged: the 20 from the feed's last line to the resting figures' tops stays). What clipped them:
  the tab strip's `ScrollView` (an `NSScrollView`, whose clip view and document cut to their bounds) and the edge-fade `.mask` over it, both
  in `TabStripScroll`. `topOverflow` opens the top of both (`ScrollClipOpener` sets `clipsToBounds` false on the scroll view, its clip view
  and its document; the mask's gradient is as much taller, upward): only the top opens, the mask's width still cuts the sides and the fades cover
  familiars on hidden tabs. Nothing else on the block clips: the plate's familiar and the moving one are plain views in the block's `ZStack`,
  and the avatar's own layers do not mask (`TrackerAvatarView`). The opening is `WorkerLogSprite.headroom(reach:band:)`: `reach` is how high the
  art can draw above the band's bottom (`WorkerLogFamiliarMetrics.reach`: from the lowest resting row to `TrackerAvatarAnimation.highestDrawnRow`,
  the canvas top, the idle effect canvas's `character_at`, the entrance's rows above it and the bubble's top, from the metadata and the shared
  bubble's height), less the band. **Input passes through** because the scroll view keeps its frame and an `NSView` takes events only inside its
  frame: the feed's lines under the opened part are hit as before (a click opens a cut line, the wheel scrolls the feed), and the familiar's art takes
  no hits (`allowsHitTesting(false)`, `TrackerAvatarView.hitTest` nil).
- **The familiar beside the plate draws in front of it** (2026-12-07). The block's `ZStack` is the tab row, then the tag (`tagLayer`), then the
  familiar's column (`focusFamiliarLayer`), then the sliding one (`movingFamiliar`), so where a bubble, an effect, an entrance or the slide in
  flight overlaps the plate, the sprite is on top. Both familiar layers take no hits (`allowsHitTesting(false)`, and `TrackerAvatarView.hitTest`
  is nil), so a click on the plate under them still reaches the plate.
- **Clicking a familiar on All selects its worker's tab**, as clicking its tab does (`store.selectWorker`: the slide plays, the keys and focus
  behave alike). The click area is the figure's resting box only (`WorkerLogSprite.takesClick`, Core; the view puts the target on the box, standing on the slot's bottom,
  only while the familiar stands on its tab and its tab is not fading out), never the headroom above it, so a click on the feed through the
  overflow reaches the feed. The familiar beside the plate takes no click. The agent stack over the All tab selects All.
  Neither changes the cursor on hover (app-ui). SwiftUI takes no synthetic click in an off-screen window (it is not key), so the
  click itself is not driven headless; the decision is Core's and its test, the placement is the render.
- **The slide.** Going from the All tab to a worker's tab slides that worker's familiar from its tab to its place beside the tag over
  `MotionStep.fast` (quick, since the feed switches to the worker's lines at once), easing out, snapped to the device grid. It steps through the designed sizes along the way (1x, 1.25x, 1.5x in equal
  shares of the slide's progress: `Slide.artIndex`), so no size pops in. **Nothing slides the other way:** returning to All puts every
  familiar, the one that stood beside the tag included, on its tab at once, and a move from one worker's tab to another's stands the new
  worker's familiar beside the tag at once. A slide plays only when nothing was focused and a worker's tag now shows
  (`WorkerLogSpriteMotion.observe`, Core), also for the remaining worker when the row shrinks to a lone one, but never for a worker that has just
  joined (a master's first, or one that replaces the last): it stood on no tab, and its familiar stands beside the plate at once. Nothing slides on the log's
  first sight, on a master switch (the restored tab is a baseline, and a slide in flight is dropped), under Reduce Motion, or when the same
  worker stays focused (a worker joining or leaving the row, or a selection that falls back to All because its worker went away). Any change of
  focus ends a slide in flight. `WorkerLogTabPositions` holds where each tab stood, read as the row lays out and scrolls and kept while the
  familiar stands on its tab, so the slide starts where the tab was.
  The band's height changes with the slide: it grows from the All tab's height to the worker tab's with the slide's own eased progress
  (`Slide.bandHeight`, snapped to the device grid; the bottom block's `TimelineView` redraws it on every frame only while a slide runs, and only triggers: a paused one keeps the date of its last entry, so every decision in a pass (the band, the plate's familiar, the moving one) reads the one live `stage.now`, and the moving and beside-the-plate familiars come from the same `place`, so two never draw and the band is never a hair short at the end), so the feed's bottom
  edge and the plate rise as the familiar does, the familiar's feet stay on the band's bottom, and nothing jumps when it lands (an end-of-slide
  change would pop the plate and the feed at the landing). Back on All the band shrinks at once, as the familiar is simply on its tab.
- **Who draws where** is Core's (`WorkerLogSpriteMotion.place`, `tabFamiliar`, `showsAllMarker`) and total: on the All tab every familiar is on
  its tab at every time, whatever slide came before and whatever clock a view reads (`onAllEveryFamiliarIsOnItsTabAtEveryTime`); on a
  worker's tab that worker's is beside the tag (moving only while its slide runs, and never after it is over) and the others are gone; a
  lone worker's is beside its tag. A tab shows its familiar on All only, never on a worker's tab (a fading leaver's included), and not while a
  joined familiar waits for its tab; the agent stack stands over All on the All tab only. The App views render those answers.
  (History: until 2026-12-05 a familiar could vanish from its tab after a worker's tab, back on All: the tab read its place at the row's `now`
  captured when the row last drew, still inside the slide back, so the tab hid it as moving, and the slide's end redrew the tab with that same
  stale `now` while the moving layer had gone with the slide. The slide back is gone, and the decision on All no longer reads a clock.)
- **Joins and leaves.** A worker that joins the attached master's row fades its tab in while the row opens room for it (the tabs after it
  slide over), over `MotionStep.standard`; then its familiar's entrance plays on the landed tab (`TrackerAvatarEntranceRig`, the
  entrance of the 1x art's `animation.json`, `TrackerAvatarEntrance` in Core), and the familiar stands on its pose where it ends. A familiar
  with no entrance art appears on the landed tab. A worker that leaves fades its tab (and, on the All tab, its familiar) out while the row closes the gap; leavers stay where they stood, even when they leave apart.
  Nothing plays when the log is first seen, when the attached master changes, when several workers appear at once in a row that had none, or
  under Reduce Motion (`WorkerLogTabsMotion`, Core, decides the timing; `WorkerLogSpriteStage.entries` merges the leavers back into the row). The
  tab row redraws on every frame only while one is playing.
- **A lone worker's entrance** (2026-12-05). A worker that joins alone (a master's first, zero to one, or one that replaces the last: the row holds no
  one else) has no tab, so its familiar plays the entrance beside the plate at the focus size, from the join: the plate shows at once as it always
  did (no fade is added), and the familiar draws its entrance in place of its pose and stands on the pose where it ends
  (`WorkerLogSpriteMotion.focusFamiliar`, `WorkerLogFamiliarDraw`; the stage reads the entrance's seconds from the focus art for a lone worker, the
  tab art otherwise: both sizes share the tick and frame count). The entrance belongs to the join, not to a place, so it plays out wherever the familiar
  stands: a second worker's arrival mid-entrance moves the first familiar to its tab (no slide, as before) and the rest plays there (its tab does not
  fade: it was already there), or beside the plate if its tab is selected; if the others leave, a survivor still entering plays the rest beside
  the plate. A settled entrance never replays: a worker leaving so one remains, a log shown again, or a master switched to with its lone worker already
  there play nothing. The block's `TimelineView` redraws on every frame while the stage reports an entrance (`isAnimatingTabs`). Its tall frames draw over
  the feed like any familiar's (the plate's familiar is a plain view in the block): checked in the renders
  (`worker-log-lone-entrance-<class>-<start|tall|mid|end|rest>`, `RENDER_ONLY`, `RENDER_SCALE=2`) and in `WorkerLogSpritesTests`.
- With the Worker Log focused and its Action dropdown closed, Return or keypad Enter attaches the only worker or the
  selected worker tab's session and focuses the terminal, using the tracker's activation path (including continue for a
  stopped session, and the switch of a headless worker to its TUI under the attach veil). The All tab has no attachment target. With the dropdown open, Return ticks its Action row.
  `⇧⌘U` (Session → Return to Master) or the floating Return To Master button centred beneath the chat header attaches
  the current worker's master from any region. The shortcut is disabled without an existing master and while a
  modal is open. Returning restores that master's selected worker tab and the app-wide Action ticks. A return from a worker
  opened through the Worker Log also moves the keys back to the log when it is still visible.
  The button enters from above with a fade and leaves the same way, like the tracker's PR chips,
  over `MotionStep.standard`; startup and Reduce Motion skip the transition.
- The log opens compact. Each line kind has a limit in lines (`WorkerChatLineKind.compactLimit`, read through
  `WorkerChatLine.visibleLineLimit`, which the view applies): thinking, a Cast run and a summon with its task 1; a say or a closing message (a
  Done with words included), a report, an order and a Blocked with its reason 2. Bare status, sub-agent, mode, guard and compaction lines are never
  cut. A cut line ends in a tail ellipsis.
- The Full transcript switch draws every line in full (`WorkerChatStore.isFullTranscript`, `toggleFullTranscript`). It is
  app-wide like the Action ticks, but unlike them it is kept across launches in `UserDefaults`
  (`Questmaster.WorkerLogFullTranscript`, `WorkerLogTranscriptPreference`), as the dock width is. Its key is `t`
  (`Keymap.Action.toggleTranscript`, resolved in `WorkerLogFilterKey.resolve` ahead of the dropdown, so it works with the
  dropdown open or closed). Its control is the top bar's transcript button, left of the funnel: the `dock-transcript-book`
  drawing (`AppIcon`), filled while the switch is on, as an action bar button draws its filled glyph when on. It shows
  whenever the funnel does, with a master attached, and a click focuses the bottom panel first.
- A click on a line the compact view can cut opens it, and a second click closes it (`WorkerChatStore.toggleLineOpen`,
  `WorkerChatLine.opensOnClick`). Only that line opens; a click on a line that fits its limit changes nothing on screen.
  Opened lines are `openedLineIDs`, in memory only. A line's id is its first record's, so a pull that folds into it (a
  working status into its orders, a later call of a cast run) keeps it open, and a filter that hides it keeps it open too.
  An id leaves the set when its line leaves the history (`pruneOpenedLines`). A re-read of a worker that joined the visible
  set with too little history renumbers its records, so their open lines close.
- Every switch and every open or close re-lays the lines out as a replacement (`relayout`: no fade-in and no glide), as a
  filter change does.
- The home folder shows as `~` in every line's text, in both modes (`WorkerChatHomePath.abbreviate`, with the store's
  `homeDirectory`, `NSHomeDirectory()` by default). Only a home path that starts a path and ends at a path boundary is
  replaced: `/Users/name/x` reads `~/x`, and `/Users/namesake` and `/opt/Users/name` keep their text. Display only; the
  records keep the backend's text.

## What an arriving entry draws

An arriving entry draws its own line. The feed's rows are blocks of about `WorkerChatMetrics.blockLines` lines
(`WorkerChatBlock`, Core), each block and each `WorkerChatLineView` an `Equatable` view whose `==` leaves the callback
out: one stack of every line was laid out whole for each entry. A block starts at a line whose id is a cut
(`WorkerChatBlock.isCut`, a hash of the id), never at a count from the feed's start, so an arriving entry changes the
last block and lines leaving the head (the line trim, the record cap) change only the blocks before the first cut still
held; blocks counted from the start would all be cut again each time the head moved. Blocks and lines share one gap,
so the rows sit exactly where a single stack put them. A value added to a line or a block must be in its `==`. The store still rebuilds every line's text for each entry, so what it runs per
line must stay cheap: `WorkerChatHomePath` answers plain ASCII with a byte search.
