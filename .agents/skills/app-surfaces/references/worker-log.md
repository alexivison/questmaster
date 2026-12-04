# Worker Log

- The Worker Log's filter (`WorkerLogFilterPanel`) is a dropdown of the Action
  checkbox rows on `dropdownChrome(.raised)`: it stands in front of the dock, so it is
  lighter than it (`item` fill, `line` border, radius 4.5), and its rows take the
  raised looks (`RowLook.raisedPick`). A checked box's mark takes the row's text
  colour. Ticking every box is an ordinary selection (the chip names all six
  and only its x clears it). The Action ticks are app-wide: one selection shared by
  every master, kept when the attached master changes (`WorkerChatStore`, in
  memory only, so not across restarts). The dropdown is as tall as its rows, up to the panel's height less the room under the bar and the
  bottom reserve (`WorkerChatMetrics.inset`, or `WorkerLogTabMetrics.reserved` when the tab row shows), and scrolls past that with the
  cursor kept in view: with Watcher above, the bottom panel is shorter
  and it scrolls sooner, never reaching behind it. The filter belongs to the
  bottom panel: its icon sits in that panel's top bar, shows only while the log
  is attached to a master and toggles the dropdown; `f` and the dropdown's keys
  work only while that panel has the keys, and the keys leaving it (to Watcher, the tracker, the terminal or a modal) close it. A click anywhere else
  on the dock, either top bar included, closes it too. Its one chip reads "Action:" in
  `textMetaHighlighted` at regular weight, then the ticked names in `textBody` **bold** (the
  current selection is what bold means), comma-separated in the dropdown's order, which is
  alphabetical (Cast, Message, Possession, Status, Summon, Thinking; `WorkerLogAction`, `WorkerLogFilter.actionSummary`), and grows with them; with nothing attached the log is
  blank, chip included. It sits on the top bar's bottom edge, `Space.item` under the title (`PanelHeaderMetrics`), and
  stays there whatever the feed is doing (first read pending or failed, empty, lines). The feed fades in under its header,
  the bar and the chip when there is one, over its `topInset` (the Quest Log's overflow mask), so lines scrolled up under
  it are never cut hard. A feed's first line sits `PanelHeaderMetrics.contentGap` (20) under the chip, or
  `PanelHeaderMetrics.bodyTopInset` (10) under the bar without one, and the fade covers that band. The feed and the
  scrolling Action dropdown also use the shared bottom fade while more rows lie below.
- The worker tag (`WorkerTagView`, from `Chat Worker Tag.png`) stands in the bottom block, over the pill tabs, at the top of the
  band (below). It names the worker whose tab is selected, or a master's only worker, whose tabs are hidden; the All tab never
  shows it (`WorkerTag.resolve`, held in `WorkerChatStore.tag`). The feed ends where the block begins, so its lines never run
  under the plate. Switching workers swaps the tag at once: it is one view per worker, so its ring never plays
  the previous worker's exit or crossfade. The plate is 50 high and as wide as the log's content: `item` fill, a 1pt `line` border, a notch
  cut from each corner, the raised shadow. On it the tracker's worker disc and status ring (a worker with no known class
  shows its agent's logo), then the worker's whole title, not the capped name the tabs and lines draw, over
  `model · effort` in `textMeta` with a `line` dot between, each on its design baseline (`WorkerTagMetrics`). Model and effort are
  what the harness reported (`model`, `reasoning_effort`), else what the worker was launched with (`requested_model`,
  `requested_reasoning_effort`), each on its own; with neither known the line is left out. On the right is the current
  turn's time (`elapsed_since`, in the plates' units), counting each second on the tracker's duration clock and shown only
  while the worker works, so an idle, stopped, blocked or done worker has none. The time sits on the title's baseline in
  every mode (`WorkerTagMetrics.timeBaseline` is `titleBaseline`, as the TUI mock draws it), so nothing moves when a worker
  switches between headless and a TUI. The model line runs on under the time's column; the title stops short of it.
  When the worker reports a health score (`WorkerTag.healthScore`, the tracker row's `health`), the detail row sits on a recessed strip
  (`pipsTop` 25 down to `pipsBottomInset` 5 above the bottom, so the model line and the TUI badge sit wholly inside it, `panel` fill and the `strip` inner shadow, as the tracker plate's narration
  strip) from the disc's right edge to the plate's right edge, with ten pips on it (`TrackerHealthPips` frames, `drawHealthPips`,
  `AppPalette.health`). The `model · effort` line and the TUI badge draw over the pips, and the time stays on the title's baseline; with no
  score the plate is as before.
  A worker whose row reports `mode: "tui"` (`WorkerTag.runsAsTUI`; headless, unknown and empty show nothing) also carries a
  TUI badge, right-aligned on the detail line's baseline under the time (from the user's `chat-worker-tag-tui.png`): the
  `disc-shell-terminal` line icon through `AppIcon`, `WorkerTagMetrics.modeGap` (5), then "TUI" in the chat font, the
  glyph and the text both in `AppPalette.chatPossession`, the Possession teal (`#2bb8a3`, its own token and used for nothing
  else but the mode line's tag below). The badge shows whatever the worker is doing, working or not. The `model · effort`
  line ends `textGap` short of it and truncates there.
- A worker's switch between headless and a TUI is a feed entry of kind `mode`: its text is exactly `tui` or `headless`, and
  an optional `reason` is `jump`, `manual` or `idle` (`WorkerFeedEntry.reason`). The line is drawn like the summon and
  dismiss lines, a muted verb and a bracketed coloured tag: "Possessed by [Summoner's Will]" for a switch to the TUI and
  "Released from [Summoner's Will]" for a return to headless, the tag in the Possession teal (`WorkerChatSegment.Style.possession`)
  and a muted " (idle)" after it when `reason` is `idle` on a return (`jump` and `manual` read the same, and a reason on a
  switch to the TUI is ignored). Any other text drops the entry, as an unknown kind is dropped (the entry still decodes, so
  an older or newer backend never breaks the feed). Mode lines have their own Action box, Possession, apart from Summon,
  which stays for sub-agents' summon and dismiss lines (`WorkerChatRecord.Kind.logAction`): the Possession tick shows
  only them, any other tick hides them, and like every box it narrows nothing while unticked. The worker tab narrows
  them like every other line, and while shown they end a worker's open Cast run.
- Orders, reports, statuses and blocked calls are all the Status box's lines (there is no Item box). The master's message to a worker is
  "Received [Scroll of Orders]" (epic), and the Working status that follows it is the turn it started, so the orders absorb
  it (`WorkerChatLineBuilder.build`): the next record from the same worker, when it is a Working status. Other workers'
  lines in between leave the fold open; any other record from that worker (a Cast, a message, a second orders) closes it,
  and so does a Done or Blocked status or a blocked call, each of which keeps its own line. The folded line keeps the orders' time, position and id, and
  lists both records as its sources, so a trim drops them together. The store rebuilds lines from its records, so a Working
  that arrives in a later pull folds into the orders already on screen. Orders with no Working after them (a message folded
  into a running turn) still show the line, and a Working with no orders before it (a watcher alert, a background task, a hook)
  stays "Started [Working]". A report is "Used [Debriefing Stone]: <its text>" (rare tag, a muted colon, then the
  text in the normal message style, line breaks kept as a message's are); the worker's closing message after it is its own
  Message line.
- A worker's blocked call is a feed entry of kind `guard`: `text` the command, `reason` the guard rule. It is drawn
  "Blocked by [Guard]: command (rule)": a muted verb, the `[Guard]` tag in the Blocked colour
  (`WorkerChatSegment.Style.blocked`), a muted colon, the command, and the rule as a muted note (none when the entry names
  no rule). It files under Status and is never cut. Like a status line, it closes the worker's open orders fold and Cast
  run, and on the All tab it cuts another worker's run as their lines do (`WorkerChatLineBuilder.build`). Its place in
  time stays true: Cast [Bash], Blocked by [Guard], Cast [Bash], not one run with the block after both.
- A worker's thinking is a feed entry of kind `thinking` (Claude's thinking blocks, Pi's thinking, Codex's reasoning
  summaries), drawn as speech: the name, then the text muted (`WorkerChatSegment.Style.muted`) with line breaks kept, and no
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
- The filter cuts the records before they are folded, so a line it hides never splits a fold (`WorkerChatStore.setShown`
  builds the shown lines from the records `WorkerLogFilter.allows(_: WorkerChatRecord)` lets through). With Thinking unticked
  a Cast run folds across the thinking between its calls, as it did before thinking existed; with it shown, Cast and thinking
  lines alternate in the order they happened. A worker's tab folds its calls across the other workers' lines, which cut
  them on the All tab, and a Status-only filter folds the orders and their Working even where a hidden Cast sat between
  them. A shown line's id is still `e<sequence>` of its first record, and `shownSources` maps each shown line to its records.
  The line trim does not follow the filter: it runs over the lines built from all the records (every line counts, shown or
  not, thinking included), so the history kept is the same with or without a filter, and the shown lines are then built
  from the records that survive. With nothing narrowed the shown lines are those built lines, built once.
- Every line but speech follows one formula: a muted past-tense verb, one bracketed tag (a Cast line's may hold several), then
  optionally a muted colon with text or a muted parenthesised note. Speech lines (a say or a message, plain; thinking, muted) have no
  verb or tag. The lines as drawn: "Started [Working]", "Became [Done]" and "Became [Blocked]" (the tag in the status's
  colour: `working`, `done`, `blocked`), "Received [Scroll of Orders]", "Used [Debriefing Stone]: text", "Cast [Bash] [Read](x3)",
  "Summoned [name]", "Dismissed [name]", "Possessed by [Summoner's Will]" and "Released from [Summoner's Will] (idle)", "Blocked by [Guard]: pkill node (process-kill)". A new
  kind of line takes a verb and a tag the same way (`WorkerChatLineBuilder.segments(for:)`).
- The Worker Log's worker tabs (`WorkerLogTabRow`) are the shared pill tabs (`PillTab`, `PillTabs.swift`), pinned to the bottom of the
  panel: All, then one pill per worker of the attached master in tracker order (`WorkerChatStore.workers`). The selected tab is the
  filled pill (`OutlineLook.tab`), the same for All and for a worker. A pill is as wide as its label plus `WorkerLogTabMetrics.labelPadding`
  each side, and never narrower than the familiar standing on it (`WorkerLogTabLayout`, Core). One tab is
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
  Tabs too many for the panel scroll sideways with no scroller (`TabStripScroll`, shared with the text tabs), in a view inset by
  `WorkerLogTabMetrics.sideInset` (the bottom corners' scoop radius plus `Space.item`, 35, a scoop exception to
  `PanelMetrics.contentInset`): the scoop reaches about 25 in along the row's bottom edge, so every tab, clipped or not, stays 10
  clear of it; a side with hidden tabs fades out over `TextTabMetrics.fadeWidth`, as the feed's top does, and covers the familiars
  standing on the pills. A change of selection scrolls it to the middle. The empty state stays centred in the room above the row.
- **Familiars on the tabs.** The bottom block is a band over the pill row (`WorkerLogTabMetrics.bandGap`, 10, apart). Each worker whose
  class has a familiar stands in its band, centred over its own pill and scrolling with it, on the All tab; over All stand the master's
  worker count in a chip and the small portrait of its familiar (`WorkerLogAllMarker`, the old "+n" marker's look). Only the All tab
  shows the marker. The art is the familiar's small art (`Resources/Familiars/<class>/company/<size>`): 1x on a pill, 1.5x beside the tag
  (`WorkerLogSpriteSize`), drawn one backing pixel to an art pixel (`WorkerLogSprite.pixelPoints`) so it stays crisp. Each familiar plays its
  worker's pose through its own `TrackerAvatarDirector`, fed by `WorkerLogSpriteStage` (App) with the rules a worker's familiar in the
  tracker's avatar slot has; a done worker's familiar is drawn at `Token.Opacity.resting` (0.45, dimmer than `dimmed`, which barely reads on the dark panel at the art's size; `WorkerLogSprite.isDimmed`, done only).
  With a worker's tab selected the pills show no familiars: that worker's stands left of the tag, at the top-left of the band. The band's height
  is the tallest figure at the focus size, rounded up to `bandStep` (5), or the tag, whichever is taller (`WorkerLogSprite.bandHeight`), so
  the bottom row keeps its height between All and a worker's tab; a master with a lone worker has the band and the tag but no pills.
- **The slide.** Selecting a tab slides that worker's familiar from its pill to its place beside the tag over `MotionStep.standard`,
  easing out, snapped to the device grid; returning to All slides it back to its pill. It steps through the designed sizes along the way
  (1x, 1.25x, 1.5x in equal shares of the slide's progress, and back down on the return: `Slide.artIndex`), so no size pops in.
  A slide plays only when the worker whose tag shows changes (`WorkerLogSpriteMotion.observe`, Core). Nothing slides on the log's first
  sight, on a master switch (the restored tab is a baseline, and a slide in flight is dropped), under Reduce Motion, or when the same worker
  stays focused: a worker deleted from the row, a worker joining, or a selection that falls back to All because its worker went away.
  `WorkerLogTabPositions` holds where each pill stood, read as the row lays out and scrolls.
- **Who draws where** is Core's (`WorkerLogSpriteMotion.pillFamiliar`, `showsAllMarker`): a pill shows its familiar on the All tab only,
  never on a worker's tab (a fading leaver's included), never while it is on its way to or from the tag, and not while a joined familiar
  waits for its pill; the count and portrait stand over All on the All tab only. The App views render those answers.
- **Joins and leaves.** A worker that joins the attached master's row fades its pill in while the row opens room for it (the pills after it
  slide over), over `MotionStep.standard`; then its familiar's entrance plays on the landed pill (`TrackerAvatarEntranceRig`, the
  entrance of the 1x art's `animation.json`, `TrackerAvatarEntrance` in Core), and the familiar stands on its pose where it ends. A familiar
  with no entrance art appears on the landed pill. A worker that leaves fades its pill (and, on the All tab, its familiar) out while the row closes the gap; leavers stay where they stood, even when they leave apart.
  Nothing plays when the log is first seen, when the attached master changes, when the master had no worker before, or under Reduce Motion
  (`WorkerLogTabsMotion`, Core, decides the timing; `WorkerLogSpriteStage.entries` merges the leavers back into the row). The
  tab row redraws on every frame only while one is playing.
- With the Worker Log focused and its Action dropdown closed, Return or keypad Enter attaches the only worker or the
  selected worker tab's session and focuses the terminal, using the tracker's activation path (including continue for a
  stopped session, and the switch of a headless worker to its TUI under the attach veil). The All tab has no attachment target. With the dropdown open, Return ticks its Action row.
  `⇧⌘U` (Session → Return to Master) or the floating Return To Master button centred beneath the chat header attaches
  the current worker's master from any region. The shortcut is disabled without an existing master and while a
  modal is open. Returning restores that master's selected worker tab and the app-wide Action ticks. A return from a worker
  opened through the Worker Log also moves the keys back to the log when it is still visible.
  The button enters from above with a fade and leaves the same way, like expanding and collapsing tracker workers,
  over `MotionStep.standard`; startup and Reduce Motion skip the transition.
- The log opens compact. Each line kind has a limit in lines (`WorkerChatLineKind.compactLimit`, read through
  `WorkerChatLine.visibleLineLimit`, which the view applies): thinking 1; a say or a closing message, a report and an
  order 2. Status, cast, possession and summon lines are never cut. A cut line ends in a tail ellipsis. Orders draw no text
  of their own today (`Received [Scroll of Orders]` only), so their cap applies to no text until one does.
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
  An id leaves the set when its line leaves the history (`pruneOpenedLines`). A re-read after a worker joins or leaves the
  visible set renumbers its records, so their open lines close.
- Every switch and every open or close re-lays the lines out as a replacement (`relayout`: no fade-in and no glide), as a
  filter change does.
- The home folder shows as `~` in every line's text, in both modes (`WorkerChatHomePath.abbreviate`, with the store's
  `homeDirectory`, `NSHomeDirectory()` by default). Only a home path that starts a path and ends at a path boundary is
  replaced: `/Users/name/x` reads `~/x`, and `/Users/namesake` and `/opt/Users/name` keep their text. Display only; the
  records keep the backend's text.
