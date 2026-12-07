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

/// The rev of each audience's instructions file in one scope, as the snapshot reports them: a short content hash that moves when
/// the text does, which the presence flags don't. An audience with no file has none.
public struct InstructionsRevs: Decodable, Equatable {
    public var shared: String
    public var master: String
    public var worker: String

    public static let none = InstructionsRevs()

    public init(shared: String = "", master: String = "", worker: String = "") {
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
        shared = try container.decodeIfPresent(String.self, forKey: .shared) ?? ""
        master = try container.decodeIfPresent(String.self, forKey: .master) ?? ""
        worker = try container.decodeIfPresent(String.self, forKey: .worker) ?? ""
    }

    /// The audience's rev, "" when it has no file.
    public func rev(_ audience: InstructionsAudience) -> String {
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
public enum InstructionsScope: Hashable {
    case general
    case project(String)

    public var projectID: String? {
        if case .project(let id) = self {
            return id
        }
        return nil
    }

    /// The audiences the scope has a slot for: the general scope has all three; a project has one slot, for both roles, which
    /// is its shared one.
    public var audiences: [InstructionsAudience] {
        switch self {
        case .general:
            return InstructionsAudience.allCases
        case .project:
            return [.shared]
        }
    }
}

/// One instructions row as a page draws it: the slot, and whether it has a file.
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
    /// A general slot is named for its audience; a project's one slot is its shared instructions.
    public var title: String {
        scope == .general ? audience.title : "Shared instructions"
    }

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

    /// The row's one line: who gets the slot's text.
    public var description: String {
        switch (scope, audience) {
        case (.project, _):
            return "Added to this project's master and worker sessions, after the general instructions."
        case (.general, .shared):
            return "Added to every project's master and worker sessions."
        case (.general, .master):
            return "Added to every project's master sessions."
        case (.general, .worker):
            return "Added to every project's worker sessions."
        }
    }
}

public enum InstructionsSettings {
    /// The rows of a scope: Shared, Master and Worker for the general scope, and the one shared row for a project, from the
    /// presence the snapshot reports for it.
    public static func rows(scope: InstructionsScope, presence: InstructionsPresence) -> [InstructionsSlotRow] {
        scope.audiences.map {
            InstructionsSlotRow(audience: $0, scope: scope, hasFile: presence.hasFile($0))
        }
    }

    /// What the group's caption says about opening an editor: Edit needs an attached Questmaster session.
    public static func caption(scope: InstructionsScope, edit: InstructionsEditAvailability) -> String {
        switch edit {
        case .available:
            return "Open in editor opens the file in the attached session's terminal."
        case .unavailable(.noProject):
            return "This project is no longer listed."
        case .unavailable(.noAttachedSession):
            return scope == .general
                ? "Attach a Questmaster session to edit these instructions."
                : "Attach a Questmaster session to edit this project's instructions."
        }
    }
}

/// How tall an instructions text field is: it starts at `minimum`, grows with its text, and scrolls past `maximum`.
public enum InstructionsFieldHeight {
    public static let minimum: CGFloat = 100
    public static let maximum: CGFloat = 200

    /// The field's height for text whose laid-out height, insets included, is `contentHeight`.
    public static func height(contentHeight: CGFloat) -> CGFloat {
        min(max(contentHeight, minimum), maximum)
    }
}
