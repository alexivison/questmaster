# Interaction states

One set of state rules covers the whole app. A view asks for a state's look
(`RowLook`, `OutlineLook`, `ActionBarButtonLook`, `PlateBand` in
`Core/Rendering/InteractionLook.swift`) and draws it; it never picks a palette
colour by state itself. The colours are `StateColor` cases, which `AppPalette`
builds its matching entries from (`SharedUI/Theme.swift`).

The mouse highlights, the keys move the cursor, and a click acts. The pointer
shows the hover look (`RowLook.hovered`: a 1pt `controlBorder` outline, no fill,
text and icon unchanged, on every surface; hover adds no fill and keeps the resting text, so it reads apart from the selection)
on the row under it, via `stateRow`, and moves no list's cursor or
selection. Return, Tab and Save
commit the keyboard cursor; a row the pointer only crossed needs a click. The
one exception is the tracker while it has the keys: hover moves its cursor
(`highlightOnHover`, real pointer motion only), and its list doesn't scroll to
a cursor the pointer moved, and drops a key scroll still queued
(`PointerCursor`). A resting pill tab is `item`
filled, so tabs have no hover look.

**One highlight border** (decided 2026-12-17, the user: "The highlight border should be brighter, at least on the selected section so I see it. let's
do this right; Check the app for which color is used for highlight, and we shall use the same for ALL. (I think it could be the controlBorder, not sure)";
asked whether only the Battle Report or the whole app, they chose the whole app): every hover outline and every highlight or cursor outline is
`controlBorder` (#768390), the colour a focused field, a selected tab, a dock frame in focus and a shell cursor already draw (the toast also
wears it at rest, the user's choice on 2026-12-24; `shadows-and-components.md`). `line` is for resting
borders, dividers and frames only, never for a mark of hover or cursor; the hover was `line` (#474f59) before, which nearly vanished on the lit
Battle Report card's panel. A new hover or cursor outline takes it from `RowLook` (never a literal `line`).

The "cursor" in these rules is the keyboard cursor, not the mouse pointer, so the rules say nothing against a
pointing-hand pointer over a text link. The app sets none today (only the split divider's resize pointer,
`MainSplitView`). Links in rendered Markdown (the artifact viewer, the Dashboard chat: MarkdownUI) are SwiftUI `Text`
runs with a link attribute: SwiftUI exposes no frame per link, and selectable text (`.textSelection(.enabled)`) takes
the I-beam, so a pointing hand there needs a custom text view. Left as is (2026-12-16, quest qst-1797393295); a link
still opens on a click. Quest and Worker Log text is plain, with no links.

A region has the keys while it's focused and no modal is drawn
(`NavigationStore.hasKeys`); its focus looks follow that. Inside the dock only
the focused panel has them (`NavigationStore.hasKeys(_: DockPanel)`). When the
user leaves a region or panel, a selection that lasts (a tab row's) and a
cursor whose design draws an unfocused state (the artifact list's) stay one
step dimmer; a pure cursor with no lasting selection and no designed unfocused
state (the tracker's, Watcher's: `RowLook.cursor`) hides, and shows
again where it was when the keys come back.

| Element | State | Look |
|---|---|---|
| Plain pick-to-open row (dropdowns, filter suggestions) | rest | no fill, `textBody` #ADBAC7, icon tile border `line`, icon and meta `textMeta` #8D9AA8 |
| | highlighted, area focused (`RowLook.highlighted`) | `item` fill, `textSelected` #C4D0DC, icon tile border `controlBorder`, icon `textSelected`, meta `textMetaHighlighted` #9DA7B1 |
| | highlighted, area unfocused (`RowLook.highlightedUnfocused`) | `item` fill, `textBody` text and icon, icon tile border `controlBorder`, meta `textMeta` #8D9AA8 |
| | missing file (`RowLook.missingFile`) | the row's look with a `warn` icon |
| | marked for deletion (`MarkLook`) | `accent` diamond in the row's left gutter |
| Plain row | under the pointer (`RowLook.hovered`) | 1pt `controlBorder` outline, no fill; text, icon and meta as at rest. The Battle Report's session rows keep this for the pointer and for the keyboard cursor, on every card, lit or not (the user, 2026-12-17: "the hover and selection also change the background color...", so hover and cursor have no fill); only the row the pane shows wears the brighter highlight fill (`DashboardLook.highlightFill`; `app-surfaces` `references/dashboard.md`) |
| Scooped list card (artifacts, quests, projects and unlisted folders, via `RowLook.listItem`) | rest | `item` fill, 1pt `line` border, resting text and icon |
| | under the pointer | `controlBorder` border; fill, text, icon and weight unchanged; no cursor or selection change |
| | highlighted or selected | `controlBorder` border and the underlying look's brighter text and icon; unfocused artifact highlights keep the dimmer text step; only a lasting selection is bold |
| Row on a raised surface (the Worker Log filter's dropdown, drawn in `item`) | rest (`RowLook.raisedRest`) | no fill, `textBody`, icon and meta as at rest |
| | highlighted (`RowLook.raisedHighlighted`) | `line` fill, one step above the surface (an `item` fill would vanish on it), `textSelected`, meta `textMetaHighlighted` |
| | under the pointer | the same 1pt `controlBorder` outline, no fill; text, icon and meta as at rest |
| Lasting-selection row | selected (`RowLook.selected`) | `item` fill, **bold** `textSelected`; the Quest Log's card also keeps its `controlBorder` border |
| Tab (agent tabs, Settings sidebar) | rest (`OutlineLook.tabRest`) | `item` fill, `line` outline, `textBody`; the disc `item` with a `line` ring |
| | selected (`.tabSelected`) | `line` fill (raised), `controlBorder` outline, `textSelected`; the disc `panel` with a `controlBorder` ring |
| | selected, area unfocused (`.tabSelectedUnfocused`) | as selected, `textBody` |
| Text tab (the Worker Log's worker tabs, the Quest Log's project tabs, the Artifacts' Session/All) | rest (`TextTabLook.rest`) | no outline or fill, `textMeta`, regular |
| | under the pointer (`.hovered`) | `textBody`, regular |
| | selected (`TextTabLook.tab`) | **bold**, the selected tab's label colour: `textSelected` while the panel has the keys, `textBody` without them; the pointer adds nothing |
| Field | rest / focused (`.fieldRest` / `.fieldFocused`) | `line` / `controlBorder` border (`fieldChrome`) |
| Dock panel frame | rest / focused (`OutlineLook.frameRest` / `.frameFocused`) | 2pt `lineSoftSubtle` / `controlBorder` |
| Icon button (dock top bar) | rest / under the pointer | `RowLook` icon: `textMeta` / `textSelected` |
| Action bar button, recessed (`ActionBarButtonLook`, any button not active or on) | rest | `well` fill (the window colour, a step darker than the bar), `lineSoftSubtle` border, line glyph in `textMeta` |
| | under the pointer | border `controlBorder`, icon `textSelected` (line glyph); fill unchanged |
| Action bar button, raised | active (the tracker or the dock panel it opens shows) | `item` fill, `line` border, filled glyph in `textSelected` |
| | under the pointer | border steps up to `controlBorder`; fill, glyph and icon unchanged |
| | toggle on (caffeinate) | raised, as active, but the filled glyph in `accent` (the one gold; on toggles only, never active or pointed-at) and the on look (`OnLook`): a 2pt `brassActive` inner glow at 15% and the working spinner (`SpinnerRingView`) turning round the 1pt border; under the pointer the border steps up as above |
| Dock title (the top bar's title) | rest / refresh running (`PullRequestStore.isRefreshing`) | `accent` text on the bar's `panel` fill, no border or fill; refresh running: the working spinner (`SpinnerRingView`) beside it, not the on look |
| Tracker plate | cursor, while the tracker has the keys (`PlateBand.showsCursor`) / under the pointer / recolouring | `textSelected` / `controlBorder` / `accent` band; no band otherwise |
| | attached: the session open in the terminal (`TrackerAttachedDot`) | a 5pt dot (`Space.row`) in the project colour (`TrackerNameplateColor.barLightness`, the project name's and side diamonds'), its centre `Space.item` left of the disc's left edge and level with the disc's centre; no shadow, no band, hit shape, layout or number change |
| Shell row (the tracker's shell rows) | rest (`RowLook.shellRest`) | no fill, title and glyph `textMeta`, glyph disc `item` rim (a filled row's disc takes the look's own rim) |
| | under the pointer | the hover look (1pt `controlBorder` outline), on a resting row only |
| | keyboard cursor, while the tracker has the keys (`RowLook.shellCursor`) | 1pt `controlBorder` outline inside the row, no fill, text and glyph as at rest, regular weight |
| | the viewed shell (`RowLook.selected`) | `item` fill, **bold** `textSelected` |
| | the cursor on the viewed shell (`RowLook.shellSelectedCursor`) | the fill and bold, plus the `controlBorder` outline |


`StateRulesScanTests` (in the logic-test runner) scans `app/Sources/App` and
fails on a raw colour outside `Theme.swift`, a `StateColor`/`textSelected`
outside the token layer, `brassActive` or `ActionBarButtonLook` outside the action bar (the on look is `OnLook`, which the caffeinate toggle uses), a
view picking a colour by a state flag, and a hand-rolled dropdown or field. It
must find no breaks.

## Context menus

- A row's right-click menu offers every action its surface's keys have for a row (decided 2026-12-24, the user). The items are Core's
  (`RowMenu`, `RowMenus.swift`), drawn by `RowMenuItems`; a view never lists its own buttons. A new row key gets its item in the same change:
  `RowMenusTests` fails until the menu has it.
- An item acts on the row it was opened on, and names no key equivalent, which would bind the key app-wide. The destructive item is last,
  in a section of its own, and keeps its confirmation.
