# Shadows, shared components and look rules

- Bold means selected and appears only in a lasting-selection list, a text tab row's selected tab or a selection chip's value. Artifacts
  have no selected state: picking one opens it.
- Dividers inside rows are `line` in every state.
- Brass and glow mean "on": a toggle that is on (caffeinate). It takes the one shared on look (`OnLook` in Core, drawn by
  `OnLookGlow` and `OnLookSpinner`): the brass band inside the edge at 15%, and the working spinner turning round the
  outline. Nothing else takes it; a dock's refresh spinner beside its title is not an on look. A toggle that is on also
  takes the gold icon (`accent`, the caffeinate bolt): on toggles only, never an active button, a selection or a focus.
  One gold, `accent`
  #D7B13D, for titles, project headers and marks; never for selection or focus.
- Shadows come only from an elevation token (`Elevation` in `SharedUI/Theme.swift`), never numbers at the call site;
  each is a black drop shadow, and a shadow drawn inside a clip is a bug (draw it outside, as `scoopedPanel` and
  `ScoopedLayerChrome` do). The look stays flat, so everything at panel level takes the one tight shadow, `raised`
  (black 35%, blur 4, 1.5 down): tracker plates, their discs and PR chips, every dropdown (`SuggestionDropdown`), the dock's
  panels, the action bar header and the toast; there is no softer panel level. A layer that draws a shadow leaves
  `raised.bleed` (7.5) of room past its shape (the plates' `TrackerPlateDesign.silhouetteMargin` and the toast's
  `ToastBanner.shadowMargin` are 10). `modal` (45%, blur 30, 10 down): every in-window modal, the Quest Log included. An inner shadow, the one kind that belongs inside
  its clip, is a `Recess` token in the same file (`portrait`: 3 deep, blur 1, black 20%, the sheets' portrait discs).
  Panel and dock borders are 2pt `lineSoftSubtle` (`ScoopedRectangle.borderWidth`). A dock panel's frame lifts to
  `controlBorder` while it has keyboard focus and no modal is drawn, and only the focused panel's does
  (`OutlineLook.frame`, `ShellFocusCoordinator.updateRegionKeys`). The toast is the one surface that wears `controlBorder` at
  rest, on an `item` fill (the user's choice, 2026-12-24, so it gets noticed); it marks no hover or focus. Pressed is
  0.8 opacity; disabled is window fill with `item` border and label (the shared
  button styles).
- Use the shared components: `stateRow` for rows (`ListRow` for the tracker's
  plates), `PillTab`/`PillTabRow` for agent and settings tabs (no icon: no disc),
  `TextTabRow` for text tabs (the Worker Log and the Artifacts' Session/All),
  `SectionHeader`, `ProjectSidebarRow` and `sidebarRow` for a sidebar (the Dashboard's and the Quest Log's), `ProjectColorBar` for a project's colour (those rows and the Quest Log's list),
  `fieldChrome`/`FormTextField` for fields, `FilterBar` for filter fields,
  `SuggestionDropdown` for every dropdown and suggestion list (`dropdownChrome`
  is its box, for a dropdown that isn't a list of suggestions), `FilterChip` for
  filter chips (`ClearableChip` for a selection with an x), the `AngledButton`
  styles for buttons.
- ⌘Z and ⇧⌘Z work in every text field through the Edit menu. A multi-line field sets `allowsUndo` and hands out its own
  `UndoManager`; text it takes from outside the user's typing goes through `replaceTextFromOutside` (`TextUndo.swift`),
  since old undo steps name ranges of the old text.
