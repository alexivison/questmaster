---
name: app-ui
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). Rules for any SwiftUI or AppKit view, token, colour, spacing, animation, key handling, empty or loading state or modal in Questmaster's app (app/Sources/App, app/Sources/Core). Read before editing views; covers the interaction-state looks, the 5-point spacing scale, the motion tokens, modal key routing, and the three scan tests (StateRulesScanTests, SpacingRulesScanTests, MotionRulesScanTests) that fail on a break.
---

# Questmaster app UI rules

Read this before you edit a view under `app/Sources/App` or a token under `app/Sources/Core/Rendering`. The rules most often broken come first. When this file and the live code disagree, trust the code; the scan tests are the executable authority.

## The three scan tests

They run in `swift run --package-path app QuestmasterLogicTests` and must find no breaks. Each failure message names the reference below.

| Test | Fails on | Rules |
|---|---|---|
| `StateRulesScanTests` | a raw colour outside `Theme.swift`; a `StateColor` or `textSelected` outside the token layer; `brassActive` or `ActionBarButtonLook` outside the action bar; a view picking a colour by a state flag; a hand-rolled dropdown or field | `references/interaction-states.md`, `references/shadows-and-components.md` |
| `SpacingRulesScanTests` | a raw layout number in a view (`.padding`, stack spacing, `.frame`, `EdgeInsets`, `.offset` …) outside a `*Metrics`/`*Layout`/`*Design` enum; a scale value restated as a number instead of its `Space` step; a length constant that is not a multiple of 5 | `references/spacing.md` |
| `MotionRulesScanTests` | a literal animation duration, delay or SwiftUI curve; a timing-named constant assigned a literal; a `CAMediaTimingFunction` or `.timingCurve` outside the token layer | `references/motion.md` |

The scans read lines. A value passed through a helper's parameter is not seen, so the rules still apply there. Two more self-tests measure rendered pixels for what the scans cannot see (`testRenderedSpacingStaysOnTheScale`, `testSelectedSessionPanelFadesItsIconInWhenTheSessionChanges`).

## Rules that are not scanned

- The mouse highlights, the keys move the cursor, and a click acts. Hover never moves a list's cursor or selection (the tracker is the one exception). `references/interaction-states.md`.
- Use the shared components: `stateRow` for rows, `PillTab`/`PillTabRow` for agent and settings tabs, `TextTabRow` for text tabs, `fieldChrome`/`FormTextField` for fields, `FilterBar`, `SuggestionDropdown`, `FilterChip`, `AngledButton`. `references/shadows-and-components.md`.
- A view asks for a state's look (`RowLook`, `OutlineLook`, `ActionBarButtonLook`, `PlateBand`) and draws it; it never picks a palette colour by state.
- Shadows come only from an `Elevation` token, never numbers at the call site, and a shadow drawn inside a clip is a bug.
- Nothing to list is one `EmptyState` icon with no text; a list still loading is a skeleton. `references/empty-loading-states.md`.
- Every in-window modal takes its keys the same way. `references/modal-keys.md`.
- A domain decision belongs in Core, not in a view callback (see the root `AGENTS.md`).
- A container that draws a raised background (the Battle Report's lit card, a highlighted row's fill) sets `\.surfaceLevel` (Core `SurfaceLevel`); the content inside draws its ladder greys from it (`surface.panel`, `surface.lineSoftSubtle`, …) so every piece keeps its step above the raised background and its place among the pieces, fills and lines alike (`SurfaceLevel.rung`: the nearest ladder rungs, in order, each on its own rung while the ladder has them; the user, 2026-12-16, quest qst-1797393295: "I see you turned the lines and borders brighter, when I meant the backgrounds", then "retain the color hierarchy, just a couple step brighter"). An outline is not content: `stateRow` draws the shared `RowLook` outline on every surface, never lifted. Content on the window needs nothing.

## Where each token lives

| Layer | File |
|---|---|
| Colours, fonts, elevation | `app/Sources/App/SharedUI/Theme.swift` (`AppPalette`, `AppFonts`, `Elevation`) |
| Shared colours and state colours | `internal/palette/palette.json` → `Core/Rendering/ThemePalette.swift` (`ThemePalette`, `StateColor`) |
| Spacing, control heights, motion forms | `app/Sources/App/SharedUI/DesignTokens.swift` (`Space`, `ControlHeight`, `Motion`) |
| State looks | `app/Sources/Core/Rendering/InteractionLook.swift` |
| Motion steps and easing | `app/Sources/Core/Rendering/Motion.swift` (`MotionStep`, `MotionEasing`) |
| Decided icons (line and filled SVGs) | `app/Sources/App/Resources/Icons/{line,filled}`, drawn through `AppIcon` (`SharedUI/AppIcon.swift`); a status pane or chrome button takes one as an `AppGlyph`. A new glyph gets a drawing in this set, not an SF Symbol |

The colours shared with tmux (surfaces, state colours, git colours and named
display colours) come from `internal/palette/palette.json`. Run
`go generate ./internal/palette` after editing it; Core's
`Rendering/ThemePalette.swift` is generated and checked for drift by Go tests.
`StateColor` lives there; its state looks and luminance remain in
`InteractionLook.swift`. Other app-only colours remain in `Theme.swift`.

The named display colours (a session's or project's colour) are 14 hues, each with a `bright-` and a `dark-` version
(`bright-blue`, `dark-blue`; the user asked for them on 2026-12-17), plus `none`. `display_order` in the JSON fixes the
picker order (hues, then every bright, then every dark); Go's validation and the Swift pickers (`TrackerRecolorPickerState`,
`NewSessionFormModel.defaultColors`) all read that one list. A new name needs a hex in `display` and a place in the order
only. Tracker bars and project text draw a colour at 80% brightness (`TrackerNameplateColor`), so a dark version has to stay
above about 2:1 against the window after that step. `RENDER_ONLY=display-colors` renders every colour on the window.

## Before you commit a view

1. Every colour, radius and length comes from a token or a `*Metrics`/`*Layout`/`*Design` enum, and every gap is a `Space` step or a multiple of 5.
2. Every row, tab, field, dropdown and button is a shared component, and hover/cursor/selection use its look.
3. Every transition takes a `MotionStep` and the shared easing; Reduce Motion skips it.
4. `swift build --package-path app` and `swift run --package-path app QuestmasterLogicTests` pass. UI is not unit-tested; leave interactive GUI checks to the human (no AppleScript).

## References

- `references/interaction-states.md`: pointer/key/hover rules, focus rules, the state table, the `StateRulesScanTests` rule.
- `references/shadows-and-components.md`: bold, dividers, brass, elevation shadows, the shared component list.
- `references/empty-loading-states.md`: `EmptyState`, skeletons, the tracker's connection state.
- `references/modal-keys.md`: the key rules every modal follows, and the non-modal lists' keys.
- `references/spacing.md`: the 5s scale, control heights, the three scan rules.
- `references/motion.md`: motion steps, easing, Reduce Motion, modal entrance, the three scan rules.
- `references/icons.md`: `AppIcon`, the keyline rule every drawing follows, and how a surface's glyph size is set.

Decided behaviour of one surface (tracker, Worker Log, Watcher, dock, action bar, Quest Log) is in `app-surfaces`.

Testing detail: `Questmaster --render-preview <dir>` (DEBUG; `RENDER_ONLY=name,...`, `RENDER_SCALE=2`) renders the fixtures off-screen. The self-tests, renders and benchmarks are DEBUG-only and a build without DEBUG refuses their flags (it would open the real app instead), and in a DEBUG build `main` exits after the headless runners whatever they return, so a render path that returns instead of calling `exit` never falls through into the real app; an optimised run adds `-c release -Xswiftc -DDEBUG`. `RenderPreview.renderView` hosts each in a frame-based container, not as the window's content view: a content view's constraints give the window a minimum size, and a hosting view nested in them (a dock panel's body) reports its content's minimum, wrapped text at zero width, so a render came out taller than asked.
