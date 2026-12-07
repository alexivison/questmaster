import Foundation

/// A listed project, as the drafts' labels and order need it.
public struct InstructionsProjectRef: Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One slot with unsaved text: which slot, and the name the quit sheet and the failed-save landing give it.
public struct DirtyInstructionsSlot: Equatable {
    public let slot: InstructionsSlot
    public let label: String

    public init(slot: InstructionsSlot, label: String) {
        self.slot = slot
        self.label = label
    }
}

/// What quitting does once Save all has run.
public enum QuitAfterSave: Equatable {
    /// Every draft is saved: quit.
    case terminate
    /// A draft could not be saved (a conflict, too large, invalid or a refused write): cancel the quit and open Settings on it.
    case reopen(DirtyInstructionsSlot)
}

/// The quit sheet's buttons, left to right. Save all is where the focus starts; Discard never is.
public enum QuitPromptButton: CaseIterable, Equatable {
    case cancel
    case discard
    case saveAll

    public static let initial = QuitPromptButton.saveAll

    /// The button `delta` steps along (j and l forward, k and h back), wrapping at either end.
    public func moved(by delta: Int) -> QuitPromptButton {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        let next = ((index + delta) % all.count + all.count) % all.count
        return all[next]
    }

    public var title: String {
        switch self {
        case .cancel: return "Cancel"
        case .discard: return "Discard"
        case .saveAll: return "Save all"
        }
    }
}

/// Whether leaving the app (Quit, or closing the window that would quit it) asks about unsaved instructions first.
public enum QuitGate: Equatable {
    case proceed
    case ask

    /// Asks only when a draft waits and someone can answer: not after a signal, and only with a window that is on screen, minimised
    /// or hidden with the app (all of which are brought forward). A window that is closed or ordered out is no window to ask in.
    public static func decide(hasDrafts: Bool, fromSignal: Bool, windowCanShow: Bool) -> QuitGate {
        hasDrafts && !fromSignal && windowCanShow ? .ask : .proceed
    }
}

/// Which instructions drafts are waiting, and what the app does about them. Pure decisions over the editor store's states: where
/// the gold dots show (the Instructions tab, the Projects tab, a project's row), what the quit sheet lists, and where a failed Save
/// all sends the user. A draft is any text differing from its file, a conflicted one included.
public enum InstructionsDrafts {
    /// The quit sheet's title.
    public static let quitTitle = "Unsaved instructions"

    /// A project's label for its one slot's state on its row in the Projects list.
    public static let projectRowLabel = "unsaved instructions"

    /// The dirty slots in the fixed order: the general Shared, Master and Worker slots, then each project's slot in `projects`
    /// order. A project missing from `projects` (no longer listed) follows them in ID order, named by its ID.
    public static func dirtySlots(
        _ states: [InstructionsSlot: InstructionsEditorState],
        projects: [InstructionsProjectRef]
    ) -> [DirtyInstructionsSlot] {
        var result: [DirtyInstructionsSlot] = []
        for audience in InstructionsScope.general.audiences {
            let slot = InstructionsSlot(scope: .general, audience: audience)
            if states[slot]?.isDirty == true {
                result.append(DirtyInstructionsSlot(slot: slot, label: "General · \(audience.title)"))
            }
        }
        let names = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let listed = projects.map(\.id)
        let unlisted = dirtyProjectIDs(states).subtracting(listed).sorted()
        for id in listed + unlisted {
            let slot = InstructionsSlot(scope: .project(id), audience: .shared)
            if states[slot]?.isDirty == true {
                result.append(DirtyInstructionsSlot(slot: slot, label: "\(names[id] ?? id) · Shared instructions"))
            }
        }
        return result
    }

    /// A general slot has unsaved text: the Instructions tab shows its dot.
    public static func generalIsDirty(_ states: [InstructionsSlot: InstructionsEditorState]) -> Bool {
        states.contains { $0.key.scope == .general && $0.value.isDirty }
    }

    /// The projects whose slot has unsaved text: their rows show a dot.
    public static func dirtyProjectIDs(_ states: [InstructionsSlot: InstructionsEditorState]) -> Set<String> {
        Set(states.compactMap { slot, state in
            state.isDirty ? slot.scope.projectID : nil
        })
    }

    /// Some project's slot has unsaved text: the Projects tab shows a dot.
    public static func projectsAreDirty(_ states: [InstructionsSlot: InstructionsEditorState]) -> Bool {
        !dirtyProjectIDs(states).isEmpty
    }

    /// The quit sheet's sentence: "2 instructions have unsaved changes. Quitting loses them."
    public static func quitMessage(count: Int) -> String {
        count == 1
            ? "1 instruction has unsaved changes. Quitting loses it."
            : "\(count) instructions have unsaved changes. Quitting loses them."
    }

    /// After Save all has run: quit when nothing is left unsaved, otherwise open the first slot (in the fixed order) that still has
    /// unsaved text, for it was not saved.
    public static func afterSaveAll(
        _ states: [InstructionsSlot: InstructionsEditorState],
        projects: [InstructionsProjectRef]
    ) -> QuitAfterSave {
        guard let first = dirtySlots(states, projects: projects).first else {
            return .terminate
        }
        return .reopen(first)
    }

    /// Whether Save all should send a slot: its text can be saved. A conflicted, over-limit or invalid slot is left for the user.
    public static func savable(_ state: InstructionsEditorState) -> Bool {
        state.canSave
    }
}

/// How a slot's state chip reads: the word, and which tone colours its text. The chip's box is the same for every state.
public struct InstructionsSlotChip: Equatable {
    public enum Tone: Equatable {
        /// An empty slot, in meta text.
        case meta
        /// A saved or built-in text, in body text.
        case body
        /// Unsaved text, in the accent.
        case unsaved
        /// The file changed under unsaved text, in the git red.
        case conflict
    }

    public let text: String
    public let tone: Tone

    public init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    /// A pending change outranks the slot's own state: "conflict", then "unsaved", else "empty", "default", "custom" or "set".
    public init(row: InstructionsSlotRow, editor: InstructionsEditorState) {
        if editor.isConflicted {
            self.init(text: "conflict", tone: .conflict)
        } else if editor.isDirty {
            self.init(text: "unsaved", tone: .unsaved)
        } else {
            let label = row.stateLabel
            self.init(text: label, tone: label == "empty" ? .meta : .body)
        }
    }
}
