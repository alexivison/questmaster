# Quest Log

- `y` copies the selected quest ID or the marked quest IDs in list order.
- A right-click on a quest offers its keys: Send Forth…, Edit Quest…, Copy Quest ID, Select or Deselect, Abandon Quest… (`RowMenu.quest`,
  `QuestLogStore.runMenu`). It selects the quest first. On a marked quest it acts on every marked one and its titles say how many; on any
  other it acts on that quest alone, whatever is marked. A file's tile offers Open Attachment and Remove Attachment….

- **Three columns** under the header, `Space.section` apart and from the sheet's edges: the projects at the Dashboard
  sidebar's width, then the list and the page sharing the rest one to two, the list never under
  `QuestLogColumns.minListWidth`.
- **The project column** is the Dashboard's Project section (`SectionHeader`, `ProjectSidebarRow`): a header with the
  number of projects, then one row per project that has quests, in the Settings project order, with its colour bar, name
  and how many quests it has (all of them, whatever the filter says). The rows keep a plate; on the sheet, whose colour
  the plate's fill matches, it takes the panels' resting border and the raised shadow (`framed`). There is no All row.
  The rows are the Dashboard's multi-toggle filter (`QuestLogStore.projectFilter`): a click ticks a project in or out (the
  selected look: fill and bold), and with none ticked every quest shows. Quests without a project show only then. The
  filter survives closing the log; a project with no quests left drops out of it.
- **Areas and their keys** (`QuestLogArea`) follow the Dashboard's: ⇧⌘H and ⇧⌘L move the keys between the project column,
  the list and the selected quest's files, without wrapping, from the filter field too. A click takes the keys to its area.
  In the project column j and k move the cursor (the outline, shown only while the column has the keys), wrapping, `gg` and
  `G` jump, Space ticks the project, and Esc clears the filter, or with none goes back to the list. `/` still focuses the
  filter field; Return, h, l and the quest keys do nothing. ⇧⌘J and ⇧⌘K move the list from any area. There are no tabs, so
  `[` and `]` do nothing. The log opens on the list.
- **The Quest Log's list** is one flat list, newest created first (ties by id), not grouped by project
  (`QuestDisplayState.visibleQuests`), under the filter. The filter takes free text plus `@type:` and `@size:` tokens
  (`QuestListFilter`): any selected tag within a group matches, and the text, the tags and the project must all match.
  A row (`QuestLogRow.swift`) is one line, `QuestLogRowMetrics.height` high with no gap to the next: the project's
  colour bar (`ProjectColorBar`, the project column's, muted grey without a project), the title cut at its tail, and
  the size letter (S, M or L) in the meta colour. A quest without a size keeps the letter's place, so every title ends
  at the same x. A row shows no types and no project name: types are reached through the filter and Edit Quest. Its
  tooltip is the full title. At rest it has no plate; the pointer shows the hover outline, the selected row is filled
  and bold, and a marked one has a diamond before its bar. The list's indicator is `.never`, so the rows keep the
  column's width while it scrolls.
- **The Quest Log's size** follows its window by Settings' rule (`WindowSheetSize`, `app-ui` `motion.md` *Modal
  sizing*). `QuestLogColumns` and `QuestLogLayout` place the parts.
- **The page** fills the right column from under the header to the sheet's inset, its parchment scaled on each axis to
  fit. The dates and then the three buttons (Send forth, Edit, Abandon) stand on it at its foot; the buttons are 200
  wide, narrower where the page can't hold that (`QuestLogLayout.buttonWidth`), and disabled with no quest. The title,
  description and files scroll above the dates, fading at the edge that has more. The ink stands `Space.group` (40) in
  from the page's sides and `inkTop` below its top, clear of the torn edges; the buttons sit 20 above its foot.
- **Lettering.** The page's title is set in Cinzel Decorative Bold, bundled in `Resources/Fonts` with its OFL licence and
  registered for the app's process alone (`BundledFonts`); characters it lacks fall back through Core Text. The
  description, dates and buttons are in the terminal's mono. The title, description and dates grow with the page
  (`QuestLogPageType`; the user, 2026-12-29: 12pt "does read a bit small, let's make the quest details responsive"): the
  description is 13pt on a page under 700 wide, a point more for each further 200, 16 at most; the title is 2pt over it, the
  dates 2pt under, and the line heights and baselines follow. The list, the buttons and the file tiles keep their sizes.

- **Attachments.** New Quest and Edit Quest place a 150pt dashed drop area above the body text, with the image
  glyph, “Drag and Drop or Choose a File” and filename chips directly beneath it, wrapping onto further rows
  within the form's width. Long filenames truncate in the middle and keep their path tooltip. The body retains
  a minimum editor height; when many chip rows exceed the modal, the form scrolls vertically above its buttons.
  Choose a File and ⇧⌘A open
  the file picker; local file/image drops use the same draft. The chips have no kind label or divider, and their
  x removes an existing or pending file. Saving copies regular files into the private quest library (up to 20
  per quest, 25 MiB each). New Quest is 540 × 620; Edit Quest is 450 × 690 with 150pt Cancel/Save buttons.
- **Page attachments and dates.** Saved attachments appear in a wrapping grid of 65pt tiles beneath the
  description. Images use bounded thumbnails; other files and unavailable previews show their filenames.
  Clicking a tile opens the stored copy in its default application. Removing an attachment or deleting its quest
  removes the copy, leaving the original alone.

- **Opening focus.** New Quest opens on the project field, whether or not the current session's repo prefilled it
  (`NewQuestFormModel.focusedField`); Tab then walks to the attachments and the body as below. Edit Quest opens on the body.
- **Attachment keys.** The New/Edit form's attachment area is a field between size (or project on New Quest) and
  the body. Tab/⇧Tab and ⌃J/⌃K reach it; h/l and ←/→ cycle Choose a File and the chips. Return chooses or opens
  the focused file; d or Delete removes that chip from the draft. ⌘Return still saves from the area. A received
  file takes the cursor and is brought into view. Returning to this field from another field focuses the drop
  box, so Return can choose another file without stepping back through existing chips. Hover never moves the cursor.
- **Quest Log file focus.** l/→ (also ⇧⌘L) enters the selected quest's thumbnails; h/l steps files, h before the first
  file, ⇧⌘H or Esc returns to the list, and j/k resumes quest movement. Return/o opens the focused file. d or Delete
  confirms removing that file's stored copy. After its final file is removed, the file area keeps focus until the
  user leaves, so another d cannot become quest deletion. The cursor survives refreshes on an adjacent file.
- **Native drops.** The quest drop target is an AppKit hosting view registered for file URLs and file promises
  (including the screenshot-thumbnail overlay). It accepts drops only for the top quest form. The terminal
  rejects file drops while any modal is drawn and checks again before inserting asynchronously received paths.
  Promised files use private temporary directories, at most 20 files per drop and two receive operations at a time,
  with a 30-second timeout. Save waits for receipt. The draft retains these files through the save acknowledgement;
  removing the final referenced file or cancelling the form releases the temporary copy.
