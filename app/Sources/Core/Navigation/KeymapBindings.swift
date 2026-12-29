import Foundation

extension Keymap {
    /// What a key does, named for the action rather than the screen it is on. A surface asks `matches(_:_:)` for
    /// the action it takes. The chords for each action are in `chords(for:)`, the only place a key is named.
    public enum Action: CaseIterable, Hashable {
        // Lists and read surfaces (`ListKeyResolver` turns these into a `ListCommand`)
        case moveUp
        case moveDown
        case pageUp
        case pageDown
        case halfPageUp
        case halfPageDown
        /// `gg`: the first press arms it (`GPrefixTracker`), the second jumps.
        case jumpToTop
        case jumpToBottom
        case open
        case openExternal
        case openDiff
        case back
        case toggleMark
        case focusFilter
        case copyID
        case copyURL
        case copyPath
        case refresh
        case delete
        case previousTab
        case nextTab
        case edit

        // Screen-specific: no meaning shared with another screen
        case editRepo
        // Settings: K and J step up and down through the sidebar's sections, and move the highlighted row while the
        // Projects list is arranging (not ⌥k/⌥j: window managers such as AeroSpace take those system-wide)
        case previousSection
        case nextSection
        // Settings' Projects list: r arranges and n adds
        case arrangeProjects
        case addProject
        case startQuest
        case toggleFilterMenu
        /// The Battle Report's message field: `i` puts the keys in it, as vim's insert does.
        case composeMessage
        /// The prompt box in the message field: a number picks that row.
        case pickChoice
        /// The Battle Report's detail pane: `a` puts the keys on its Artifacts section, `p` on its Pull Requests (decided 2026-12-16).
        case focusArtifacts
        case focusPullRequests
        /// The Battle Report's sessions list: expands or collapses the card of the cursor's row (decided 2026-12-23).
        case toggleCard
        /// The Battle Report's sessions list: `s` pauses the cursor's session (stops its running turn), `S` a master and its workers.
        case pauseSession
        case pauseGroup
        /// The same two while the message field has the keys, for the session it sends to: Esc, as in the session's terminal, and ⇧Esc.
        case pauseFromField
        case pauseGroupFromField
        /// The Worker Log's Full transcript switch: every line in full, or cut to its kind's compact limit.
        case toggleTranscript

        // Focus: ⇧⌘H/J/K/L move between regions and dock panels; ⌃h/j/k/l hand focus across to the list
        case focusLeft
        case focusDown
        case focusUp
        case focusRight
        case handoffLeft
        case handoffDown
        case handoffUp
        case handoffRight

        // Sheets and forms
        case submit
        case createFromPrompt
        /// ⌘S: saves the focused document field (an instructions slot in Settings).
        case saveDocument
        case attachQuestFiles
        case cancel
        case tab
        case backTab
        case nextField
        case previousField
        /// Plain j and k in a modal (`ModalKeys`): they move a modal's rows or select fields, and type in a form with
        /// text fields. The lists' own `moveUp` and `moveDown` keep the arrows.
        case modalMoveUp
        case modalMoveDown
        case cycleLeft
        case cycleRight
        case optionCycleLeft
        case optionCycleRight
        /// The segment at a picker field's end: the model's effort (`PickerSegmentKey`).
        case cycleSegment
        case cycleClass
        /// Space in the tags field: it types nothing, since no type name has a space (`QuestTagsField`).
        case space
        case refreshModels
        case recentPaths
        case backspace
        case suggestionUp
        case suggestionDown
        case suggestionPrevious
        case suggestionNext
    }

    /// The chords each action takes. Add a key by adding its chord to the action; a rebinding replaces the list.
    public static func chords(for action: Action) -> [Chord] {
        switch action {
        case .moveUp: return [.code(126), .character("k")]
        case .moveDown: return [.code(125), .character("j")]
        case .pageUp: return [.code(116), .character("b", [.control])]
        case .pageDown: return [.code(121), .character("f", [.control])]
        case .halfPageUp: return [.character("u", [.control])]
        case .halfPageDown: return [.character("d", [.control])]
        case .jumpToTop: return [.character("g")]
        case .jumpToBottom: return [.character("G")]
        case .open: return [.code(36), .code(76)]
        case .openExternal: return [.character("o")]
        case .openDiff: return [.character("d")]
        case .back: return [.character("h"), .code(53), .code(123), .character("[", [.control])]
        case .toggleMark: return [.character(" ")]
        case .focusFilter: return [.character("/")]
        case .copyID: return [.character("y")]
        case .copyURL, .copyPath: return [.character("Y")]
        case .refresh: return [.character("r")]
        case .delete: return [.character("d")]
        case .previousTab: return [.code(33), .character("[")]
        case .nextTab: return [.code(30), .character("]")]
        case .edit: return [.character("e")]

        case .editRepo: return [.character("E")]
        case .previousSection: return [.character("K")]
        case .nextSection: return [.character("J")]
        case .arrangeProjects: return [.character("r")]
        case .addProject: return [.character("n")]
        case .startQuest: return [.character("s")]
        case .toggleFilterMenu: return [.character("f")]
        case .composeMessage: return [.character("i")]
        case .pickChoice: return (1...9).map { .character(String($0)) }
        case .focusArtifacts: return [.character("a")]
        case .focusPullRequests: return [.character("p")]
        case .toggleCard: return [.character("c")]
        case .pauseSession: return [.character("s")]
        case .pauseGroup: return [.character("S")]
        case .pauseFromField: return [.code(53), .character("[", [.control])]
        case .pauseGroupFromField: return [.code(53, [.shift])]
        case .toggleTranscript: return [.character("t")]

        case .focusLeft: return [.character("H", [.command])]
        case .focusDown: return [.character("J", [.command])]
        case .focusUp: return [.character("K", [.command])]
        case .focusRight: return [.character("L", [.command])]
        case .handoffLeft: return [.code(4, [.control])]
        case .handoffDown: return [.code(38, [.control])]
        case .handoffUp: return [.code(40, [.control])]
        case .handoffRight: return [.code(37, [.control])]

        case .submit: return [.code(36), .code(76), .code(36, [.command]), .code(76, [.command])]
        case .createFromPrompt: return [.character("s", [.control])]
        case .saveDocument: return [.character("s", [.command])]
        case .attachQuestFiles: return [.character("A", [.command])]
        case .cancel: return [.code(53), .character("[", [.control])]
        case .tab: return [.code(48)]
        case .backTab: return [.code(48, [.shift])]
        case .nextField: return [.character("j", [.control])]
        case .previousField: return [.character("k", [.control])]
        case .modalMoveUp: return [.character("k")]
        case .modalMoveDown: return [.character("j")]
        case .cycleLeft: return [.code(123), .character("h")]
        case .cycleRight: return [.code(124), .character("l")]
        case .optionCycleLeft: return [.code(123, [.option])]
        case .optionCycleRight: return [.code(124, [.option])]
        case .cycleSegment: return [.character("e"), .code(14, [.control])]
        case .cycleClass: return [.code(14, [.control])]
        case .space: return [.code(49)]
        case .refreshModels: return [.code(15, [.control])]
        case .recentPaths: return [.character("r", [.control])]
        case .backspace: return [.code(51)]
        case .suggestionUp: return [.code(126)]
        case .suggestionDown: return [.code(125)]
        case .suggestionPrevious: return [.code(35, [.control])]
        case .suggestionNext: return [.code(45, [.control])]
        }
    }

    public static func matches(_ press: KeyPress, _ action: Action) -> Bool {
        chords(for: action).contains { $0.matches(press) }
    }

    /// The first character an action's chords type, uppercased for a tooltip: `F` for `f`.
    public static func badgeCharacter(for action: Action) -> String? {
        chords(for: action).lazy.compactMap { chord -> String? in
            guard case .character(let character) = chord.key else {
                return nil
            }
            return character.uppercased()
        }.first
    }

    public static let arrowKeyCodes: Set<UInt16> = [123, 124, 125, 126]

    /// The keys that type no text, so a search field never takes them as a character: Tab, Esc and the arrows.
    public static let nonTextKeyCodes: Set<UInt16> = arrowKeyCodes.union([48, 53])

    /// The direction a focus chord (⇧⌘H/J/K/L) moves, and how a press of it routes: a repeat is consumed without
    /// moving, so holding the chord moves once.
    public enum NavigationChord {
        public enum Route: Equatable {
            case passThrough
            case consume
            case navigate(NavigationDirection)
        }

        public static func direction(for press: KeyPress) -> NavigationDirection? {
            if Keymap.matches(press, .focusLeft) { return .left }
            if Keymap.matches(press, .focusDown) { return .down }
            if Keymap.matches(press, .focusUp) { return .up }
            if Keymap.matches(press, .focusRight) { return .right }
            return nil
        }

        public static func route(for press: KeyPress, isRepeat: Bool) -> Route {
            guard let direction = direction(for: press) else {
                return .passThrough
            }
            return isRepeat ? .consume : .navigate(direction)
        }
    }
}
