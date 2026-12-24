# Motion

Every one-shot transition takes a step from the motion tokens, so the app moves at two paces, on one easing (and a second for what travels across the window). A view never
states a duration or a curve. Core holds the numbers (`MotionStep`, `MotionEasing` in `Core/Rendering/Motion.swift`), the
App target the forms each framework takes (`Motion` in `SharedUI/DesignTokens.swift`).

**A change the user caused lands at once; a change that happened to them animates** (decided 2026-12-24, the user). A
toggle tells the user nothing they do not know, so motion only delays the result. A card that grows because a worker
joined is news, and its motion says what changed. The user's one exception is the **page switch** between the terminal
view and the Battle Report (`app-surfaces` `references/dashboard.md`), which keeps its fades, slides and rise and the
header's selection pill.

- **At once**, with no fade, slide or scale: the dock and its panels, the tracker column and Zen Mode, the Battle
  Report's own sidebar, right column and terminal, and every in-window modal's opening and closing. The dock keeps one
  path when it opens or hides by itself too.
- **Still animated although the user can cause it:** the Battle Report list's height motion (a card's collapse, the
  View menu ticks and the filters, as well as news; the user likes that it makes the height change look intentional),
  the Quest Log's unroll, ink, page swap and overflow cue, the artifact rows' select-mode toggle, the Return To Master
  button, the selected-session panel's icon fade, the Worker Log familiar's slide to its tag and the toast (a copy
  or a delete raises it; asked for by the user, 2026-12-24).

| Step | Seconds | Role |
|---|---|---|
| `MotionStep.fast` | 0.1 | a small change: a page swap or overflow cue in the Quest Log, the artifact rows' select-mode toggle, the cast bar's fade, the page switch's page and pane fades |
| `MotionStep.standard` | 0.15 | a layout move: the page switch, the toast rising from the window's bottom edge as it fades in and fading out in place, cast-row open/close and PR chips coming and going, the Quest Log's unroll, the worker chat's glide and arrival fade, the attach veil, the selected-session panel's icon fade, the status ring's crossfade, exit sweep, flash and exit fade, the cast bar's finish flash |

- **Pace** (decided 2026-12-24, the user: "a tad bit faster"): both steps were a fifth longer before, 0.12 and 0.18.
- **One easing:** ease out, quick at first and settling, as the cubic Bézier (0, 0, 0.58, 1), the system's own `.easeOut`.
  `Motion.timingFunction` is its Core Animation and AppKit form, `Motion.animation(_:after:)` its SwiftUI form, and
  `MotionEasing.eased` the same curve for a transition stepped by hand (the Worker Log's tabs and familiar).
- **A second easing, Snappy**, for a thing that travels across the window (decided 2026-12-14): the Bézier (0.2, 0, 0, 1): it leaves
  faster and settles longer than the ease-out (at half the time it is 0.88 of the way, the ease-out 0.68). Numbers in `MotionEasing.snappyControlPoints`;
  `Motion.snappyTimingFunction` is its Core Animation form, `Motion.snappyAnimation(_:)` its SwiftUI form, and `MotionEasing.snapped` the same curve sampled.
  It is for movement of a shape from one place to another only: the header page switch's selection pill, the Battle Report's list rising into place
  and sinking away (`PageRise`) and its sidebar and pane sliding in (`DashboardSlideState.slide`). The page and pane fades of the same switch take the ease-out on `fast`, like every other fade. Every other one-shot stays on the ease-out.
- **One breathing easing**, for a continuous animation that eases up and back (the cast bar's
  pulse): ease in and out, the Bézier (0.42, 0, 0.58, 1), the system's `.easeInEaseOut` (numbers in
  `MotionEasing.breathingControlPoints`). `Motion.breath` is its Core Animation form, drawn in steps (below). A one-shot
  never takes it, and a pulse takes no other curve; a new continuous animation (a skeleton's breath) uses it too.
- **Reduce Motion is read once**, in `Motion.reducesMotion` (a var, so a render or a benchmark can set it). Under it every step is 0:
  `Motion.animation` returns nil (the change lands at once), `Motion.configure` gives an AppKit context no duration, and
  Core Animation code checks `Motion.reducesMotion()` and adds no animation (a duration of 0 means "the default" there). A
  transition is skipped, not shortened; a fade is skipped too. A Core Animation view that already gets `reduceMotion`
  from the SwiftUI environment (the status ring, the cast bar) skips on that and takes its step lengths from
  `Motion.duration`; the ring's exit and crossfade are skipped under it, so the ring just goes.
- **A modal opens and closes at once** and takes clicks as soon as it shows (`ModalLayer`, then `ModalFitView`). The
  fit to the window is the fit view's AppKit bounds, so events and text geometry map exactly.
- **Modal sizing.** A modal is sized by its content, at a fixed size (`QuestLogMetrics.sheetSize`, `ModalFormMetrics.size`), and
  the fit scales it down for a smaller window. `InWindowModal.margin` (the shell gap) is kept clear on each side. A modal that
  should follow its window reads `EnvironmentValues.modalRoom` instead: the window's area less that margin on each side,
  current as the window resizes, nil outside the host. Settings is the one that does (`SettingsSheetLayout`): 71% of its
  window's width and 88% of its height (Notion's settings modal; the window is the room plus the margins), at least 1000 x 760
  (below which the fit takes over) and never more than the room, with its page column growing to 800 wide and centred beside
  the sidebar (`EnvironmentValues.settingsColumnWidth`, read by every page; none is a static width). A key cursor's fill spans
  exactly that column; everything under a group's label is inset `SettingsMetrics.contentInset` (`settingsContentInset()`, built
  into `SettingsRow`, `SettingsSubheading`, `SettingsFootnote` and `SettingsNotice`), while the header, a group's label and its
  rule span the column. The sidebar's first label is `sidebarFirstLabelTop` down so its cap tops share a line with the title's.
  Settings' pill tabs (sidebar, agent tabs, Display's segments) take `PillTabMetrics.Size.large`: a 30 pill, 35 disc and 12pt
  label, the page's text size; every other pill tab keeps `.regular`.
- **Sequencing** is a step too: `Motion.animation(.standard, after: .fast)` starts one step late (the Quest Log's paper
  unrolls as the log opens, and the ink follows 0.1 s behind it, so ink never shows past the paper's edge).
- **One-shot only.** The terminal shares the main thread, so a transition runs once and nothing keeps running. Prefer
  Core Animation; SwiftUI's `withAnimation` and `.animation(_:value:)` are fine for a short one-shot. Continuous
  animations (`SpinnerRing`/`WorkingSpinner`, the cast bar's fill, pulse and shimmer, the skeleton
  pulses, the compacting portrait's pulse) keep their own periods, named as a `period` or a duration learned at runtime, and are outside the steps. An
  animation that ends, even one of those views' (a flash, an exit, a crossfade), takes a step.
- **A continuous animation is drawn in steps.** While a Core Animation loop eases between two values, the window server
  composes the display on every refresh (120 a second on a ProMotion display) for as long as it runs, however small the
  layer. So a continuous animation is a discrete `CAKeyframeAnimation` that holds each of a list of values in turn,
  `MotionLoop.stepsPerSecond` (30) of them a second (`MotionLoop`, Core): `Motion.lap` for an endless turn or sweep at an
  even pace (the spinner, the shimmer), `Motion.breath` for an endless up-and-back on the breathing easing (the pulses,
  the skeletons), `Motion.run` for one long run that holds its end (the cast bar's fill, with no more steps than the
  pixels it crosses), `Motion.cycle` for a list of values held in turn, endlessly (the Battle Report's thinking dots). A view never builds an endless animation itself. One-shots stay eased: they end within a step.
- **A new transition** picks `fast` or `standard`; a step is added to `MotionStep` only for a new pace the app doesn't have
  yet, never a one-off number.
- **Selected-session panel:** the disc's icon is the class portrait; a shell, tmux or orphan session shows the shell
  row's terminal glyph (`ShellTerminalGlyph`, scaled with the disc, `textMeta`); no class, or nothing attached, leaves the
  disc empty. The icon fades in once when the attached session or its portrait changes, over `standard`; the old icon goes
  at once and the first draw doesn't fade. It is one Core Animation opacity animation (clear to full,
  `Motion.timingFunction`) on the icon's own layer, run by the render server, so SwiftUI redraws nothing for it
  (`IconFade`, a hosting view like `SkeletonPulse`'s; no `.id`/`.transition` re-creation per switch). The disc is drawn in
  layers so only the icon fades: the base (with the strips, one Canvas), the icon's one `IconFade` layer, and the
  overlay (a Canvas). The icon key is empty when the disc has none, and an empty key never fades, so a switch fades only
  an icon coming in: one fade a switch that brings an icon in (from an empty disc too), none to an empty disc. A change
  with no window or the same key adds no fade; a new key (an empty one too), leaving the window, or any update under
  Reduce Motion drops one still running.

`MotionRulesScanTests` (in the logic-test runner) scans `app/Sources/App` and fails on a break:

- **raw-duration**: a number literal as an animation's `duration:` / `.duration =` / `.delay(` /
  `setAnimationDuration(` (0 is allowed), or a SwiftUI curve built outside the token layer (`.easeOut`, `.snappy`,
  `.spring`, `.default` … in `withAnimation`, `.animation` or an `Animation` value; they carry a default duration of
  their own); a repeating SwiftUI animation is no exception.
- **duration-constant**: a constant or local whose name ends in a timing word (duration, delay, time, fade, crossfade,
  sweep, flash, transition, glide, unroll) assigned a non-zero literal, typed or inferred (`let fadeTime = 0.4`); it
  comes from a step. A continuous animation names its `period`.
- **raw-easing**: any `CAMediaTimingFunction(` (by name or control points) or `.timingCurve(` outside the token layer.
  A one-shot takes `Motion.timingFunction`. There is no exception by file or by neighbouring line: a finite animation
  and a continuous one are held to the same rules, and a continuous one passes them by naming its `period`.
- **raw-loop**: an endless animation built outside the token layer (`repeatCount = .infinity`, `.repeatForever(`,
  `autoreverses = true`). It takes `Motion.lap` or `Motion.breath`. The one exception is the sprite player
  (`Tracker/TrackerAvatar.swift`), whose loops are frames held in turn already.

The scan reads lines, so a duration passed through a helper's parameter isn't seen.

To record the selected-session panel's icon fade frame by frame:
`RENDER_ONLY=selected-session-fade-gif QUESTMASTER_ANIMATION_SLOWDOWN=6 … --render-preview <dir>` (`QUESTMASTER_ANIMATION_SLOWDOWN` stretches every step in DEBUG builds so the recorder can sample it).
