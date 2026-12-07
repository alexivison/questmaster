import Foundation

/// Which audiences have a saved instructions file in one scope, as the snapshot reports them. A slot with no file is empty,
/// or, for a general master or worker slot, the built-in default.
public struct InstructionsPresence: Decodable, Equatable {
    public var shared: Bool
    public var master: Bool
    public var worker: Bool

    public static let none = InstructionsPresence()

    public init(shared: Bool = false, master: Bool = false, worker: Bool = false) {
        self.shared = shared
        self.master = master
        self.worker = worker
    }

    private enum CodingKeys: String, CodingKey {
        case shared
        case master
        case worker
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shared = try container.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        master = try container.decodeIfPresent(Bool.self, forKey: .master) ?? false
        worker = try container.decodeIfPresent(Bool.self, forKey: .worker) ?? false
    }

    public func hasFile(_ audience: InstructionsAudience) -> Bool {
        switch audience {
        case .shared:
            return shared
        case .master:
            return master
        case .worker:
            return worker
        }
    }
}

/// Who an instructions slot is for: every role, masters, or workers. The raw value is the wire name.
public enum InstructionsAudience: String, CaseIterable, Equatable {
    case shared
    case master
    case worker

    public var title: String {
        switch self {
        case .shared:
            return "Shared"
        case .master:
            return "Master"
        case .worker:
            return "Worker"
        }
    }
}

/// Whose instructions a slot is: every project's (general) or one project's, by its ID.
public enum InstructionsScope: Equatable {
    case general
    case project(String)

    public var projectID: String? {
        if case .project(let id) = self {
            return id
        }
        return nil
    }
}

public enum InstructionsAction: Equatable {
    case edit
    case clear
}

/// A focus stop on a page with instructions rows: a row's audience, and which of its two actions the keys are on.
public struct InstructionsStop: Hashable {
    public var audience: InstructionsAudience
    public var action: InstructionsAction

    public init(audience: InstructionsAudience, action: InstructionsAction = .edit) {
        self.audience = audience
        self.action = action
    }

    /// The stop a page opens on: the first row's Edit.
    public static let first = InstructionsStop(audience: InstructionsAudience.allCases[0])

    /// The stop with a Clear or Reset that has no file to remove falls back to its row's Edit.
    public func resolved(presence: InstructionsPresence) -> InstructionsStop {
        action == .clear && !presence.hasFile(audience) ? InstructionsStop(audience: audience) : self
    }

    /// The same row's other action, `delta` steps over (h and l). Clear is there only when the row has a file; a step past
    /// either end stays put.
    public func shifted(by delta: Int, presence: InstructionsPresence) -> InstructionsStop {
        let current = resolved(presence: presence)
        guard presence.hasFile(audience) else {
            return current
        }
        return InstructionsStop(audience: audience, action: delta > 0 ? .clear : .edit)
    }

    /// The row `delta` steps down or up (j and k), held inside the rows, keeping the action when the next row has it, else on
    /// its Edit.
    public func moved(by delta: Int, presence: InstructionsPresence) -> InstructionsStop {
        let audiences = InstructionsAudience.allCases
        let index = audiences.firstIndex(of: audience) ?? 0
        let next = min(max(index + delta, 0), audiences.count - 1)
        return InstructionsStop(audience: audiences[next], action: action).resolved(presence: presence)
    }
}

/// One instructions row as a page draws it: the slot, its state, and whether Clear or Reset shows.
public struct InstructionsSlotRow: Equatable, Identifiable {
    public let audience: InstructionsAudience
    public let scope: InstructionsScope
    public let hasFile: Bool

    public init(audience: InstructionsAudience, scope: InstructionsScope, hasFile: Bool) {
        self.audience = audience
        self.scope = scope
        self.hasFile = hasFile
    }

    public var id: InstructionsAudience { audience }
    public var title: String { audience.title }

    /// The slot's state: a file is "custom" in the general scope and "set" in a project's. With no file a general master or
    /// worker slot is the built-in "default", and any other slot is "empty".
    public var stateLabel: String {
        switch (scope, hasFile) {
        case (.general, true):
            return "custom"
        case (.project, true):
            return "set"
        case (.general, false):
            return audience == .shared ? "empty" : "default"
        case (.project, false):
            return "empty"
        }
    }

    /// Reset returns a general master or worker slot to its default; every other slot is cleared to empty.
    public var removeLabel: String {
        scope == .general && audience != .shared ? "Reset" : "Clear"
    }

    /// The row's one line: who gets the slot's text, and what lacking a file means.
    public var description: String {
        let sessions = scope == .general ? "every project's" : "this project's"
        switch audience {
        case .shared:
            return "Added to \(sessions) master and worker sessions."
        case .master:
            return "Added to \(sessions) master sessions."
        case .worker:
            return "Added to \(sessions) worker sessions."
        }
    }

    /// The actions the row offers: Edit always, and Clear or Reset once a file exists.
    public var actions: [InstructionsAction] {
        hasFile ? [.edit, .clear] : [.edit]
    }
}

public enum InstructionsSettings {
    /// The three rows of a scope, Shared then Master then Worker, from the presence the snapshot reports for it.
    public static func rows(scope: InstructionsScope, presence: InstructionsPresence) -> [InstructionsSlotRow] {
        InstructionsAudience.allCases.map {
            InstructionsSlotRow(audience: $0, scope: scope, hasFile: presence.hasFile($0))
        }
    }

    /// What the group's caption says about opening an editor: Edit needs an attached Questmaster session.
    public static func caption(scope: InstructionsScope, edit: InstructionsEditAvailability) -> String {
        switch edit {
        case .available:
            return "Edit opens an editor in the attached session's terminal."
        case .unavailable(.noProject):
            return "This project is no longer listed."
        case .unavailable(.noAttachedSession):
            return scope == .general
                ? "Attach a Questmaster session to edit these instructions."
                : "Attach a Questmaster session to edit this project's instructions."
        }
    }
}
