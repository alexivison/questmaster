import Foundation

/// What a Settings key asks the focused page to do. The page applies it to its focused stop: a row, a field, a select or a
/// search. Core decides which command a press is (`SettingsKeys.route`); the sheet and its pages carry it out.
public enum SettingsKeyCommand: Equatable {
    /// j and k, and ⇧⌘J and ⇧⌘K: the next (+1) or previous (-1) stop on the page.
    case moveStop(Int)
    /// h and l, ← and →, and ⇧⌘H and ⇧⌘L: the focused stop's value, back (-1) or forward (+1). A stop with no value does nothing.
    case changeValue(Int)
    /// Return and ⌘Return: acts on the focused stop. It opens, toggles, runs, or enters a text field or a search.
    case activate
    /// Esc: leaves the focused field or search, cancels arranging, goes from a project's page back to Projects, or closes
    /// Settings.
    case back
    /// K and J: the sidebar's previous (-1) or next (+1) entry. A project's page steps from Projects.
    case page(Int)
    /// [ and ] on Models: the previous (-1) or next (+1) agent tab.
    case agentTab(Int)
    /// r on Projects: starts arranging.
    case arrange
    /// n on Projects: Add Project, with the highlighted folder's path filled in.
    case add
    /// K and J while arranging: the highlighted project moves up (-1) or down (+1).
    case moveArrangedRow(Int)
    /// ⌘S: saves the focused document field, typing in it or not.
    case save
}

/// How a Settings press routes.
public enum SettingsKeyRoute: Equatable {
    /// The page acts on the press.
    case command(SettingsKeyCommand)
    /// The focused text, search or colour takes the press: typing, the caret, or the text system's own keys.
    case typed
    /// The page takes the press and does nothing with it, so no field and no text system sees it.
    case consumed
    /// Not a Settings key: a command key that the menu or the system takes.
    case passThrough
}

/// What a press routes against: the page it arrives on, whether the focused stop takes typed text, and whether Projects is
/// arranging.
public struct SettingsKeyState: Equatable {
    public var page: SettingsSection
    /// The focused stop takes typed text: a text field being typed in, a model or reasoning search, or a colour search.
    public var editing: Bool
    /// Projects is in arrange mode.
    public var arranging: Bool
    /// The text being typed in spans lines: Return types a line break instead of ending the typing.
    public var multiline: Bool

    public init(page: SettingsSection, editing: Bool = false, arranging: Bool = false, multiline: Bool = false) {
        self.page = page
        self.editing = editing
        self.arranging = arranging
        self.multiline = multiline
    }
}

/// The Settings key model, the same on every page. j and k move between stops, h and l (and ← and →) change the focused stop's
/// value, Return acts on it, and Esc steps back one level. Typed letters belong to a focused text, search or colour; no letter
/// starts a search from the normal state. Tab, ⇧Tab, ⌃J, ⌃K and Space take no action. K and J step the sidebar, and [ and ]
/// switch the agent tabs on Models only. The ⇧⌘ chords are the shared ones, as in every modal. ⌘S saves a document field.
/// In a multi-line field Return types a line break and Esc ends the typing.
public enum SettingsKeys {
    public static func route(_ press: Keymap.KeyPress, in state: SettingsKeyState) -> SettingsKeyRoute {
        if let direction = Keymap.NavigationChord.direction(for: press) {
            return .command(navigation(direction))
        }
        if press.modifiers.contains(.command) {
            if Keymap.matches(press, .saveDocument) {
                return .command(.save)
            }
            return Keymap.matches(press, .submit) ? .command(.activate) : .passThrough
        }
        return state.editing ? typedRoute(press, multiline: state.multiline) : normalRoute(press, in: state)
    }

    /// A picker search's own keys inside Settings: `PickerFieldKey`'s, without its Tab. Tab would be a second key out of a search,
    /// so it takes nothing here and the route swallows it. Nil means the search takes the press as typing.
    public static func searchCommand(_ press: Keymap.KeyPress, mode: PickerFieldMode, showsSuggestions: Bool) -> PickerFieldCommand? {
        if Keymap.matches(press, .tab) {
            return nil
        }
        return PickerFieldKey.command(press, mode: mode, showsSuggestions: showsSuggestions)
    }

    /// ⇧⌘J and ⇧⌘K step through a page's stops, and ⇧⌘H and ⇧⌘L change a stop's value, in every state.
    private static func navigation(_ direction: NavigationDirection) -> SettingsKeyCommand {
        switch direction {
        case .down:
            return .moveStop(1)
        case .up:
            return .moveStop(-1)
        case .left:
            return .changeValue(-1)
        case .right:
            return .changeValue(1)
        }
    }

    /// The focused text, search or colour takes what it types. Esc leaves it, and Return ends it. Tab, ⇧Tab, ⌃J and ⌃K are
    /// swallowed, so no second key leaves a field.
    private static func typedRoute(_ press: Keymap.KeyPress, multiline: Bool) -> SettingsKeyRoute {
        if Keymap.matches(press, .cancel) {
            return .command(.back)
        }
        if Keymap.matches(press, .submit) {
            // A document field takes Return as a line break; Esc ends its typing (⌘Return still does).
            return multiline ? .typed : .command(.activate)
        }
        return isFieldStep(press) ? .consumed : .typed
    }

    /// A press with no field focused in typing: the page's own keys, then the keys that take nothing.
    private static func normalRoute(_ press: Keymap.KeyPress, in state: SettingsKeyState) -> SettingsKeyRoute {
        if Keymap.matches(press, .cancel) {
            return .command(.back)
        }
        if Keymap.matches(press, .submit) {
            return .command(.activate)
        }
        if isFieldStep(press) {
            return .consumed
        }
        if Keymap.matches(press, .modalMoveDown) {
            return .command(.moveStop(1))
        }
        if Keymap.matches(press, .modalMoveUp) {
            return .command(.moveStop(-1))
        }
        if Keymap.matches(press, .cycleLeft) {
            return .command(.changeValue(-1))
        }
        if Keymap.matches(press, .cycleRight) {
            return .command(.changeValue(1))
        }
        if Keymap.matches(press, .previousSection) {
            return .command(state.arranging ? .moveArrangedRow(-1) : .page(-1))
        }
        if Keymap.matches(press, .nextSection) {
            return .command(state.arranging ? .moveArrangedRow(1) : .page(1))
        }
        if state.page == .modelsAndReasoning {
            if Keymap.matches(press, .previousTab) {
                return .command(.agentTab(-1))
            }
            if Keymap.matches(press, .nextTab) {
                return .command(.agentTab(1))
            }
        }
        if state.page == .projects, !state.arranging {
            if Keymap.matches(press, .arrangeProjects) {
                return .command(.arrange)
            }
            if Keymap.matches(press, .addProject) {
                return .command(.add)
            }
        }
        if Keymap.matches(press, .space) || isVerticalArrow(press) {
            return .consumed
        }
        // Any other letter, digit or mark types nowhere in the normal state, so it is taken; a command key is not.
        return Keymap.KeyPress.isPrintable(press.character) ? .consumed : .passThrough
    }

    /// Tab, ⇧Tab, ⌃J and ⌃K: the keys that moved between fields in the modal forms, which take nothing in Settings.
    private static func isFieldStep(_ press: Keymap.KeyPress) -> Bool {
        Keymap.matches(press, .tab)
            || Keymap.matches(press, .backTab)
            || Keymap.matches(press, .nextField)
            || Keymap.matches(press, .previousField)
    }

    /// ↑ and ↓ move nothing in Settings: the sheet's rows move with j and k alone.
    private static func isVerticalArrow(_ press: Keymap.KeyPress) -> Bool {
        press.modifiers.isEmpty && (press.keyCode == 125 || press.keyCode == 126)
    }
}
