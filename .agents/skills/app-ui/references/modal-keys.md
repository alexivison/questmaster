# Modal keys

While an in-window modal is drawn, the window confines keyboard events and view shortcuts to the modal overlay.
The terminal, tracker and dock resume keyboard handling as the last modal closes. Standard text editing
and the Quest Log's own menu shortcuts still work through the menu's modal routing.

**Modal keys.** Every in-window modal takes its keys the same way: its focused field's own keys first (a picker's, the
path's, the prompt's), then `ModalKeys.command` (`Core/Navigation/ModalKeys.swift`). A sheet states whether it has text
fields (`ModalKeyContext.hasTextFields`), and the focused part decides the rest:

- **A form with text fields** (New Session, Add Project, the tracker's edit sheets, New Quest): Tab, ⇧Tab, ⌃J and
  ⌃K move between its fields, from a select too, so a form never gets stuck. j and k type. The prompt keeps Tab as text.
- **A list or a select-only modal** (the Quest Log's list, a delete confirmation, Edit Repo's colour): j and k move its rows
  or fields. Tab, ⇧Tab, ⌃J and ⌃K take the press and do nothing, so it never reaches the terminal.
- **Arrows**: ↑ and ↓ never move a modal. A suggestion dropdown takes them first (`suggestionUp` and `suggestionDown`),
  a text field's caret takes them, and anywhere else they are taken and do nothing.
- **Unchanged**: ⇧⌘J and ⇧⌘K move in every modal; ←/→ and h/l cycle a select; ⇧⌘H and ⇧⌘L as before; Return and Esc as
  before; in a search, printable keys type, and Tab or Return picks a suggestion. ⌥k is no field key.

**The quit sheet** ("Unsaved instructions", raised by Quit while an instructions slot has unsaved text) is a modal with no
text field: its three buttons, Cancel, Discard and Save all, are the focus ring's stops. j, k, h and l (and ⇧⌘J, ⇧⌘K, ⇧⌘H,
⇧⌘L) move it round them, wrapping; Tab, ⇧Tab, ⌃J, ⌃K and the arrows take the press and do nothing; Return acts on the focused
button; Esc is Cancel. It opens on Save all, never on Discard. While Save all waits on its writes every key is held.
(`QuitPromptModel`; the decisions are `InstructionsDrafts` and `QuitPromptButton` in Core.)

**Settings** is not a modal: it has its own key model, the same on every page (`Core/Settings/SettingsKeys.swift`, routed by
`SettingsSheetModel.handle`). It takes no `ModalKeys`.

- j and k (⇧⌘J, ⇧⌘K) move between the page's stops. h and l, ← and → (⇧⌘H, ⇧⌘L) change the focused stop's value; a stop with
  no value takes the key and does nothing.
- Return (⌘Return) acts on the focused stop: it opens, toggles, runs, or enters its field or search. Return on a field that
  is taking typing ends it.
- Esc leaves the focused field or search, cancels arranging, goes from a project's page back to Projects, and otherwise
  closes Settings.
- K and J step the sidebar's pages in its visual order (Agents, Instructions, Projects, Display, Tmux, Daemon); from a project's page
  they step from Projects. [ and ] switch agent tabs on Agents only. On Projects, r arranges and n adds; while arranging, K
  and J move the row.
- Space, ↑, ↓, Tab, ⇧Tab, ⌃J and ⌃K take nothing outside a field. Inside one, Tab, ⇧Tab, ⌃J and ⌃K are swallowed, and typed
  letters belong to the field. No letter starts a search from the normal state.
- **Instructions text fields** are multi-line (`SettingsKeyState.multiline`): Return types a line break, Esc (or ⌘Return)
  leaves the field keeping its unsaved text, and ⌘S saves the focused field on the Instructions page and a project's page.
  Between fields, j and k move rows and h and l move along a row's buttons (Revert, Save, Load file, Overwrite, Clear or
  Reset, Open in editor).
- Each page opens on its top-most stop, also when Settings first opens: Agents on the hand-off limit, Instructions and
  Projects on their first row, Tmux on Restart (even while sessions block it), a project's page on its name. j and k follow the page top to bottom: on Agents the limit, the
  budget, the Enabled switch, then the Master and Worker model and effort fields; on Tmux Restart, Open, Reveal, Check, Reload. Daemon only shows, so it has no stop.
  Esc from a project's page returns to Projects with that project's row highlighted.
- **The Quest Log** applies the rule per focused part: its filter is a text field, its project
  column and its list are lists (`ListCapabilities.modalMoves`), and ⇧⌘H and ⇧⌘L move between them (`QuestLogArea`). With no suggestion showing, the filter's ↑/↓ are the caret's (`FilterFieldKey`'s
  `arrowsMoveList` is off there), while ⌃p and ⌃n still move the list, as vim's previous and next do.

Non-modal lists (the tracker, the dock's lists, Watcher, the Worker Log) keep their own keys, arrows included
(`ListKeyResolver`'s `moveUp` and `moveDown`).


The quest form's attachment area is a select in the field order: h/l or ←/→ moves between Choose a File and its
chips, Return chooses or opens the cursor's file, and d/Delete removes the chip. Entering the attachment field from
another field returns to Choose a File. The chips wrap into rows; h/l follows their file order across rows.
⌘Return submits. In the Quest Log,
l/→ enters the file area, h/l traverses it, Return/o opens a file, and d/Delete asks to remove it. Esc returns to the
quest list first; j/k resumes quest movement. The normal modal Tab and vertical-arrow rules remain in force.
