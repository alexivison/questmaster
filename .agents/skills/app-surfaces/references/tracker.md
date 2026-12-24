# Tracker

- A master's workers are always circles under its plate (`TrackerWorkerSummaryRow`); there is no worker row in the tracker. The
  cursor, the numbers and ⌘1-9 walk the masters and shells, never a worker (`TrackerSessionShortcuts.selectableSessions`). A worker with
  no master in its project shows as a lone circle. A worker's plate is drawn only in the Worker Log's tag (`worker-log.md`), which
  also takes the worker's edit, delete and copy-ID keys and its context menu. The tracker's own `d` plans its delete over every session
  (`TrackerCommand.delete(sessionID:)`), not only the selectable rows; its recovery target is a master or shell, never a worker.
- A right-click on a plate or a shell row offers its keys (`RowMenu.session`): Open Session, Edit Session…, Edit Repo… (only in a repo), Copy
  Session ID, Delete Session….
- The attached dot follows the attached session, never the cursor or the pointer. A master's own plate carries it, and so does
  the plate of the master whose worker is attached (that worker's circle shows no dot); a shell carries none (its
  filled, bold row marks it), and neither does nothing attached. It sits in the list's leading gutter (a master's reaches
  12.5 left of its row), drawn outside the plate's silhouette layers, which clip at their margin.
- A jump to a headless worker (its row's `mode` is `headless`) switches it to a TUI first: a click or Return on
  its row, ⌘1-9, or the Worker Log's Return. `SessionCoordinator.switchToTUI` sends the `tui` mutation under the terminal
  pane's attach veil (`TerminalShellView.showSwitchVeil`, the same `TerminalAttachSkeleton`) and keeps it up until the row
  reports `tui`, the mutation fails or `HeadlessJumpGate.timeout` passes, then attaches as any jump does; a failure or
  timeout is logged, not shown. The daemon bounds the `tui` mutation at 60 s, so the veil's timeout and the client's wait
  for its reply are both 70 s (`ServeMutationTimeout.tui`; other mutations keep 35 s), and the mutation runs on its own
  queue so the wait holds up no other mutation. The decisions are Core's (`HeadlessJump`, `HeadlessJumpGate`,
  `TrackerActivationAction.switchToTUI`). The worker already attached is switched in place. A stopped headless worker
  takes the same `tui` mutation, which starts it again as a TUI (`.agents/skills/tmux-lifecycle/SKILL.md`); the app then
  attaches afresh after `didContinueSession`, even to the worker it still counts as attached. Restoring the last-viewed session at launch, delete recovery and moving the highlight
  never switch a worker. Any later activation supersedes a waiting jump, a click, Return or ⌘1-9 on the session already
  attached included (`SessionCoordinator.focusCurrentSession`): the user stays, the veil lifts, and the late row flip
  attaches nothing. A deleted worker lifts the veil as gone, even when its `tui` mutation failed, and attaches nothing.
  The row's `model` and `reasoning_effort` (and the launch request's `requested_*`) show in the Worker Log's worker tag
  (`worker-log.md`), not on the plates.
- Launch restore attaches the last-viewed session while it is live, a headless worker included (its pane stays blank
  until a click switches it). When it is not live, the fallback is the newest live master (`TmuxRoute.startupChoice`),
  not the newest live session: workers are newer than their master and run headless, so that would be a blank one.
  Workers come last, with shells and sessions the tracker does not list in between. The roles come from the tracker, so
  the pick waits for its first snapshot while the connection is still `connecting` (5 s at most), then falls back to
  the newest live session.
- Shells are not plates: every shell, tmux and orphan row leaves its repo group for the shell rows (`TrackerShellSection`,
  drawn by `TrackerShellRow`), pinned below the avatar's session banner. A shell's own display colour tints its title in every
  state; none leaves the state's text colour.

Spacing of the tracker's portraits and shell section (the general scale is `.agents/skills/app-ui/references/spacing.md`). Portraits sit on 5s too: the master's disc spans 0-50 and the worker item's 20-60 in
its row (`WorkerPlateDesign`), and plate text starts `Space.row` past the disc's round edge (55,
65; the side diamonds don't count). Logos are 0.6 of their disc (30, 24, 15),
canvases and icon, logo and mark sizes are lengths like any other. A plate disc with a class portrait carries its
agent's logo in a 25pt badge (logo 15), as big as a worker's circle, whose edge hangs `Space.row` outside the
disc on the left and below it (`TrackerPlateDesign.badgeOverhang`); the sheets' title row is a 40pt portrait disc, `Space.item`, then the 35pt field.
A shell row is 35 high (`ControlHeight.field`) and as wide as the 250pt plate column, flush with the plates, stacked with no gap
(the tracker mock's layout, not Shell Session.svg's inset and spaced rows), with a 25pt disc (`ControlHeight.compact`) 10
in and the title 10 past it. The shell section is pinned to the bottom of the tracker column (`verticalPadding` from its
edge), as tall as its rows up to `TrackerShellMetrics.maxHeight` (175, five rows), and scrolls inside itself past that;
the plates scroll in their own list above it. A static banner (`TrackerHeader`, from `Tracker Header.svg`) tops the column in
the action bar header's band: as tall as it (`TrackerListMetrics.headerHeight`) and as wide as the tracker column, from the plates'
left edge through the PR badge column's right edge (`TrackerListMetrics.columnWidth`, 290: the 250 plates and the 40 badge column; the
2pt band allowance past it is not covered), so it covers the chips' column even with no watches. Its left edge is the plates' column
(`TrackerListMetrics.sidePadding`; the disc starts there, only a plate's agent badge hangs `badgeOverhang` outside), and its top and
bottom edges are level with the action bar header's: the pane and the header both start `ShellMetrics.sideCardInset` below the
window's top, and the tracker root ignores the safe area (`.ignoresSafeArea()`) as the header does, because under the window's
full-size-content titlebar the hosting view gets a 12pt top safe area that pushed the banner 12pt below the header
(the headless renders have no titlebar and cannot show it).
It has no keys and no hover look, does not scroll with the plates or dim with a dropped connection, and goes with the pane when
the tracker hides. The frame is the action bar header's scooped panel (`scoopedPanel`, `ActionBarMetrics.scoopRadius`, raised
elevation, the panel fill and `lineSoftSubtle` border), not the SVG's own frame; the SVG is 354 wide, wider than the 290 column,
so the wordmark keeps the SVG's scale (109 wide) and sits centred, shifted `TrackerHeaderMetrics.svgShift` into the
narrower frame. It is drawn as the SVG's own path data (`TrackerHeaderArt`; the SVG is kept in
`app/Tests/QuestmasterLogicTests/Fixtures/tracker-header.svg`) in a `Canvas`: flat emblem fills from the `AppPalette.wordmark*` inks,
and the letters' angular gradient as a squashed conic gradient clipped to the letters (CoreSVG cannot draw it). The first plate
section starts at `TrackerListMetrics.firstSectionTopInset` (`Space.section`, 20) below the banner, inside the plates' list, as does the
loading skeleton, so the plates' visible top is `headerHeight` + 20 below the pane's top; no project header is drawn above it, and
the silhouette margin is only in its layers. Under the list,
`TrackerListMetrics.avatarClearance` (`Space.group`) precedes the avatar slot. Its sole stands
`TrackerListMetrics.avatarBannerGap` (`Space.item`, 10) above the session banner's id tab: the gap sits below the slot, so
the slot keeps its size, every pose moves up with it, and the plate list gives up the room. The slot and banner are 290pt wide (the plates and the PR badge column, `TrackerListMetrics.columnWidth`), left-aligned with the master plates at
`TrackerListMetrics.sidePadding`. Settings → Display saves one **Attached sprite size** preset for the attached master or worker; it applies app-wide as it changes.
The slot reserves the tallest idle figure at those sizes so attaching to another class or worker keeps the banner in place.
See [class-avatar behavior](../../class-avatar/references/behaviour.md) for size fitting and effects beyond the slot. `Space.section` separates the banner's bottom from the shells. With no
shells, the banner ends on the column's bottom edge, which the shell's `sideCardInset` already holds 20pt above the window's
bottom, level with the dock's bottom (2026-11-26; it used to add `verticalPadding` on top and stood 20pt higher). Only an attached plate (master or worker) reserves
the avatar slot and banner. With a shell, tmux or orphan attached, or no known attachment, both disappear and the plates
use their space, ending `Space.section` above the shells or `verticalPadding` above the bottom. The tracker has one cursor id; the plates'
list and the shell section each receive it only for their own rows, and a cursor the pointer moved scrolls neither
(`PointerCursor`).

The session banner (`SelectedSessionTag`) carries the attached session's id, title and project below its class sprite.
Its id tab is inset `Space.row` on each side, its band and bar clip to the rim's inner curve (`SelectedSessionTagMetrics.innerRadius`) so neither draws over the rounded corners, its title truncates, and its project bar uses the project's colour. With a health score the bar draws ten equal health pips (same rounding and slit colour as the plate, no reserve pip) from edge to edge: the points whole pips leave over widen the slits past the plate's 2pt, one point each, spread along the bar (287pt gives 26pt pips and 3pt slits), filled pips in the project's colour; with none it stays whole.
Every attached plate shows its own title, id and project, including a class without art; its avatar slot stays reserved
when no sprite is available. The banner resolver (`SelectedSessionTagContent.make`) returns no content for shell rows,
nothing attached or an unknown id, so neither banner nor avatar slot appears. A click copies the attached id. The sprite
draws over the list; the banner draws in front of the sprite, keeping its raised shadow; art hanging below the sole shows in the gap.
`SelectedSessionPanel` remains for its standalone previews. An attached worker's slot draws its master's class's familiar
in the same slot and above the same banner (`.agents/skills/class-avatar/SKILL.md`). A master's workers' familiars no longer
stand beside it here: they stand over the Worker Log's text tabs ([worker-log](worker-log.md)). The slot, banner and plate list stay put.

Master plates are `TrackerPlateDesign.plateWidth` (250pt). Worker discs keep their 20-60pt column and their plates
and cast bars end flush with the masters at x250. The straight SVG runs set the width and preserve the shapes of
portraits, corners and borders. The retained standalone selected-session panel uses the same width. The tracker content reserves
`TrackerListMetrics.contentWidth` (292pt), plus its 20pt leading gutter: the plate column, a permanent 40pt badge column
(5pt gap and 35pt chip), and the existing 2pt band allowance. No watches leaves that column empty; its width never jumps.

**Compacting** (the row's `compacting`, an overlay: `state` stays what it was; `TrackerCompactingOverlay`, Core, is the one rule, shown unless the
session is stopped). While one runs, the portrait (a master's disc, a worker's circle, the Worker Log item's disc) pulses instead of its status ring:
the full ring and its glow flash up and fade back every `pulsePeriod` (1.6 s) on the breathing easing, a lighter flash over the ring at the peak, in
`AppPalette.trackerCompacting` (`#b886e6`, a violet no status uses; `TrackerPortraitRing.pulsing`). Reduce Motion: a steady ring and glow in that colour. It
wins over every status ring, and when the compaction ends the portrait is whatever the status shows (spinner, nothing). A master plate's snippet reads
"compacting" in the narration's place (the plates never name manual or auto); the plate's own time is untouched.

A working Pi plate can show a short heading from a completed provider summary part or reasoning item. The
Pi extension reads structured summary fields from the Codex, OpenAI and Azure OpenAI Responses adapters.
The heading can span the tool work in that turn. The next ordinary assistant text, turn end or blocking prompt
clears it, and the plate falls back to its usual narration or activity. The heading stays out of the Worker Log.

Health pips: a row with a `health.score` (0 hand off, 1 fresh) draws ten pips on its plate's narration row (the master's
bar, the worker's snippet strip), under the narration text and the disc, over the strip's fill and under its inner shadow,
clipped to the strip's shape. Each pip is worth 0.1, filled whole and rounded up (`TrackerHealthPips.filled`: any score above
0 fills one, 0 none, out-of-range scores clamp). The ten are equal and run from the disc's right edge (50 on a master, 60 on a
worker) flush to the row's right edge (`TrackerHealthPips.frames`), 2pt apart at the widest whole-point width that fits (18 on a
master, 17 on a worker); points left over stay before the run. Before them, from the strip's left edge to 2pt short of the first
pip, a reserve pip behind the disc is always filled, so a sliver at the disc's edge still shows at 0. Filled pips are the `health` palette colour, empty ones the row's own `panel` colour, and the slits
between all pips the darker `well`, with no outline, so the slits show across the whole row. A row with no score draws no pips. Hovering
the plate shows `health.score_reason` in the plate's tooltip, above the switch shortcut.

Only master plates show PR chips. The stack starts at the top of the plate's project tab (`TrackerPRBadgeMetrics.topInset`,
an offset that leaves the group's reserved height alone), not the disc's top, and stacks a merge-conflicts chip first
(the Watcher's red X ring; a conflicting open or draft PR counts there only), then open, draft, merged, closed in
order, skipping zero states. `TrackerPullRequestBadge` in Core supplies the chips from snapshot totals; the daemon counts
the same live master-and-workers watch scope as the Watcher revision, counting shared PRs once. Unknown states contribute
nothing, and ending a watch removes its contribution with no retention. The chips reuse the Watcher's git glyphs and
colours (green, grey dashed, purple, red). `TrackerPRBadgeMetrics` sets their 35x20pt size and 10pt icon; each chip casts the shared `Elevation.raised` shadow, like the plates; gaps and horizontal
padding are `Space.row`, corners are `Token.Radius.segment`. Counts 1-9 use the normal font; above 9 the label is a single
`+`, with no font shrinking. Every chip's tooltip gives its exact count. Chips have no click action. A chip appears and disappears by
sliding from the top and fading over `MotionStep.standard` (skipped under Reduce Motion); chips are
keyed by state, so a count change keeps its chip in place. A master group's
height is the maximum of its plate content (including casts and worker circles) and its chip stack.
A fitting stack adds no height; a taller stack reserves room before the next master, so adjacent four-state masters
cannot overlap. The 250pt plate holds eight worker circles, with the eighth flush with the plate's right edge.
The circles are 25pt across with 5pt gaps. They start at x15, `Space.row` left of the worker item's disc, and sit
`Space.row` below the master disc or its open cast row. When there are more than eight workers, the last circle shows
how many workers are hidden.

## What an update draws

A tracker update draws only the plates it changed. `TrackerRepoSection`, `TrackerSessionRow` and the plate's three
`Canvas` layers are `Equatable` views whose `==` leaves the callbacks out, so SwiftUI skips a section, a plate or a
layer whose values did not change; before this every update ran every plate and drew its art again. A value added to
one of them must be comparable and must be in its `==`. One plate's change must run no other's body. The cost of one update on the real views is
`RenderCostBenchmark` (`QUESTMASTER_RENDER_COST_BENCHMARK=1`, with `--run-benchmarks`).
