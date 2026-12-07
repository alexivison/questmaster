import Foundation

/// One instructions slot: whose it is (every project's, or one project's) and who it is for.
public struct InstructionsSlot: Hashable {
    public let scope: InstructionsScope
    public let audience: InstructionsAudience

    public init(scope: InstructionsScope, audience: InstructionsAudience) {
        self.scope = scope
        self.audience = audience
    }
}

/// A slot's text as `instructions.read` returns it. `isDefault` says the text is the built-in default, shown for a general
/// master or worker slot with no file; `rev` is the file's content hash, "" when there is no file.
public struct InstructionsContent: Decodable, Equatable {
    public var text: String
    public var exists: Bool
    public var isDefault: Bool
    public var rev: String
    public var limitBytes: Int

    public init(text: String, exists: Bool, isDefault: Bool, rev: String, limitBytes: Int = InstructionsEditorState.defaultLimitBytes) {
        self.text = text
        self.exists = exists
        self.isDefault = isDefault
        self.rev = rev
        self.limitBytes = limitBytes
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case exists
        case isDefault = "default"
        case rev
        case limitBytes = "limit_bytes"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        exists = try container.decodeIfPresent(Bool.self, forKey: .exists) ?? false
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        rev = try container.decodeIfPresent(String.self, forKey: .rev) ?? ""
        limitBytes = try container.decodeIfPresent(Int.self, forKey: .limitBytes) ?? InstructionsEditorState.defaultLimitBytes
    }
}

/// The reply to `instructions.write`: the rev now on disk, "" when blank text cleared a slot that has no default.
public struct InstructionsWriteReply: Decodable, Equatable {
    public var rev: String

    public init(rev: String) {
        self.rev = rev
    }

    private enum CodingKeys: String, CodingKey {
        case rev
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rev = try container.decodeIfPresent(String.self, forKey: .rev) ?? ""
    }
}

/// The code the backend gives a save refused because the file changed since it was read.
public let instructionsConflictCode = "instructions_conflict"

/// A save in flight: the text and the rev it was based on.
public struct InstructionsSaveRequest: Equatable {
    public let text: String
    public let baseRev: String

    public init(text: String, baseRev: String) {
        self.text = text
        self.baseRev = baseRev
    }
}

/// The parts of a row the keys and the pointer can reach: its text field, then its buttons. Which buttons a row has depends on
/// its state (`InstructionsEditorState.parts`).
public enum InstructionsPart: Hashable {
    case field
    /// Drops the unsaved text.
    case revert
    case save
    /// A conflict's first choice: take the file's text, dropping the unsaved text.
    case loadFile
    /// A conflict's second choice: save the unsaved text over the file's.
    case overwrite
    /// Clear, or Reset for a general master or worker slot: removes the saved file.
    case remove
    /// Opens the slot in `$EDITOR` in the attached session's terminal.
    case openEditor
}

/// A focus stop on a page with instructions rows: a row's audience, and which part of it the keys are on. A project's one row
/// is the shared audience.
public struct InstructionsStop: Hashable {
    public var audience: InstructionsAudience
    public var part: InstructionsPart

    public init(audience: InstructionsAudience, part: InstructionsPart = .field) {
        self.audience = audience
        self.part = part
    }

    /// The stop a page opens on: the first row's field.
    public static let first = InstructionsStop(audience: InstructionsAudience.allCases[0])

    /// The stop with its part, or its row's field when that part is no longer there (Save once the text is saved).
    public func resolved(parts: [InstructionsPart]) -> InstructionsStop {
        parts.contains(part) ? self : InstructionsStop(audience: audience)
    }

    /// The row's part `delta` steps over (h and l), held at either end.
    public func shifted(by delta: Int, parts: [InstructionsPart]) -> InstructionsStop {
        let current = resolved(parts: parts)
        guard let index = parts.firstIndex(of: current.part) else {
            return current
        }
        return InstructionsStop(audience: audience, part: parts[min(max(index + delta, 0), parts.count - 1)])
    }

    /// The row `delta` steps down or up (j and k) among a scope's `audiences`, held inside the rows, keeping the part when
    /// the next row has it, else on its field. `parts` gives each row's current parts.
    public func moved(by delta: Int, audiences: [InstructionsAudience], parts: (InstructionsAudience) -> [InstructionsPart]) -> InstructionsStop {
        let index = audiences.firstIndex(of: audience) ?? 0
        let next = audiences[min(max(index + delta, 0), audiences.count - 1)]
        return InstructionsStop(audience: next, part: part).resolved(parts: parts(next))
    }
}

/// One slot's editor: the text last read (or saved), the unsaved text typed over it, and what has happened since. Pure
/// decisions only; the store that owns it sends the requests and feeds the replies back.
///
/// - The field shows `text`: the unsaved text when there is any, else the file's (or, for a general master or worker slot with
///   no file, the built-in default). Typing the file's own text back is no unsaved text, so an untouched default is not a draft.
/// - A file changed on disk while there is unsaved text is a conflict, never an overwrite: `conflict` holds the file's text, and
///   the user loads it or saves over it. With no unsaved text the field just refreshes.
public struct InstructionsEditorState: Equatable {
    public static let defaultLimitBytes = 8192

    /// What the field was loaded from, and the rev a save is based on. Nil until the first read.
    public private(set) var loaded: InstructionsContent?
    /// The text typed over `loaded`, nil when the field shows `loaded` as it is.
    public private(set) var draft: String?
    /// The file's current content, when it changed under unsaved text.
    public private(set) var conflict: InstructionsContent?
    /// The rev the snapshot last reported for the slot, "" for no file. Nil before the first snapshot.
    public private(set) var observedRev: String?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    /// The observed rev a read has already answered for (it failed, or the file had moved past it): the slot isn't read again
    /// for it until the snapshot's rev moves.
    private var failedRev: String?
    /// A refused save or failed read, in words the row shows.
    public var error: String?

    public init() {}

    // MARK: What the row shows

    /// The text the field shows.
    public var text: String {
        draft ?? loaded?.text ?? ""
    }

    public var isLoaded: Bool { loaded != nil }

    /// Whether a file holds the slot's text: what was read, until then nothing is known.
    public var hasFile: Bool? { loaded?.exists }

    /// The field's text differs from what is on disk (or the default).
    public var isDirty: Bool {
        guard let loaded, let draft else {
            return false
        }
        return draft != loaded.text
    }

    public var isConflicted: Bool { conflict != nil }

    public var byteCount: Int { text.utf8.count }

    public var limitBytes: Int { loaded?.limitBytes ?? Self.defaultLimitBytes }

    public var isOverLimit: Bool { byteCount > limitBytes }

    /// Why the unsaved text can't be saved, in words for the row. Only unsaved text is checked: what is on disk was checked
    /// when it was saved.
    public var validationError: String? {
        guard isDirty else {
            return nil
        }
        if isOverLimit {
            return "\(byteCount - limitBytes) bytes over the \(limitBytes / 1024) KiB limit."
        }
        if text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" && $0 != "\n" && $0 != "\r" || $0.value == 0x7f }) {
            return "Control characters other than tab and line breaks aren't allowed."
        }
        return nil
    }

    public var canSave: Bool {
        isDirty && !isConflicted && !isSaving && !isLoading && validationError == nil
    }

    /// The byte counter: kibibytes against the limit, "1.2 / 8 KiB".
    public var counterText: String {
        let used = byteCount == 0 ? "0" : String(format: "%.1f", Double(byteCount) / 1024)
        return "\(used) / \(limitBytes / 1024) KiB"
    }

    /// The word after the slot's state: what is pending on the text.
    public var pendingLabel: String? {
        if isConflicted {
            return "conflict"
        }
        return isDirty ? "unsaved" : nil
    }

    /// The row's parts, in the order they are drawn and the keys visit them: the field, then the buttons the state offers.
    /// Revert and Save show once the text differs, Save only while it can be saved; a conflict offers its two choices instead;
    /// Clear or Reset shows with a file; Open in editor shows when an editor can open.
    public func parts(hasFile fallbackHasFile: Bool, canOpenEditor: Bool) -> [InstructionsPart] {
        var parts: [InstructionsPart] = [.field]
        if isConflicted {
            parts += [.loadFile, .overwrite]
        } else if isDirty {
            parts.append(.revert)
            if canSave {
                parts.append(.save)
            }
        }
        if hasFile ?? fallbackHasFile {
            parts.append(.remove)
        }
        if canOpenEditor {
            parts.append(.openEditor)
        }
        return parts
    }

    // MARK: Typing

    /// The field's text changed. Typing the loaded text back leaves no unsaved text.
    public mutating func edit(_ text: String) {
        guard let loaded, !isSaving else {
            return
        }
        draft = text == loaded.text ? nil : text
        error = nil
    }

    /// Drops the unsaved text.
    public mutating func revert() {
        draft = nil
        error = nil
    }

    // MARK: Reading

    /// The slot has been shown or its file changed: whether to read it now. A slot that hasn't been read reads when asked;
    /// a read one reads again only when the snapshot's rev is neither the one it holds nor the conflict's.
    public func needsRead(initial: Bool) -> Bool {
        guard !isLoading, !isSaving else {
            return false
        }
        guard let loaded else {
            return initial
        }
        guard let observedRev, observedRev != failedRev else {
            return false
        }
        return observedRev != (conflict?.rev ?? loaded.rev)
    }

    /// The snapshot's rev for the slot, "" for no file.
    public mutating func observe(rev: String) {
        if observedRev != rev {
            observedRev = rev
        }
    }

    public mutating func beginLoad() {
        isLoading = true
    }

    /// A read's reply. A first read loads the slot. Later, a file with the rev already held changes nothing; another rev
    /// refreshes a clean field and raises a conflict over unsaved text (unless the unsaved text is that file's text).
    public mutating func finishLoad(_ result: Result<InstructionsContent, Error>) {
        isLoading = false
        switch result {
        case .failure(let failure):
            failedRev = observedRev
            error = failure.localizedDescription
        case .success(let content):
            // A snapshot that lags the file (a save that found it changed) would otherwise read again and again.
            failedRev = observedRev == content.rev ? nil : observedRev
            error = nil
            apply(content)
        }
    }

    private mutating func apply(_ content: InstructionsContent) {
        guard let current = loaded else {
            loaded = content
            return
        }
        if content.rev == current.rev {
            conflict = nil
        } else if let draft, draft != content.text {
            conflict = content
        } else {
            loaded = content
            draft = nil
            conflict = nil
        }
    }

    // MARK: Saving

    /// Starts a save of the unsaved text. Nil when there is nothing to save or it can't be saved.
    public mutating func beginSave() -> InstructionsSaveRequest? {
        guard canSave, let loaded, let draft else {
            return nil
        }
        isSaving = true
        error = nil
        return InstructionsSaveRequest(text: draft, baseRev: loaded.rev)
    }

    /// A save's reply. A save that went through loads what was saved. A refused one shows its reason, except a conflict, which
    /// returns true: the file is to be read again, and the read raises the conflict over the unsaved text.
    @discardableResult
    public mutating func finishSave(_ request: InstructionsSaveRequest, result: Result<InstructionsWriteReply, Error>) -> Bool {
        isSaving = false
        switch result {
        case .success(let reply):
            loaded = InstructionsContent(text: request.text, exists: !reply.rev.isEmpty, isDefault: false, rev: reply.rev, limitBytes: limitBytes)
            draft = draft == request.text ? nil : draft
            conflict = nil
            error = nil
            return false
        case .failure(let failure):
            if (failure as? ServeClientError)?.code == instructionsConflictCode {
                error = nil
                return true
            }
            error = failure.localizedDescription
            return false
        }
    }

    // MARK: Conflicts

    /// Takes the file's text and drops the unsaved text.
    public mutating func loadFileText() {
        guard let conflict else {
            return
        }
        loaded = conflict
        draft = nil
        self.conflict = nil
        error = nil
    }

    /// Saves the unsaved text over the file's: the file's rev becomes the base. Nil when the unsaved text is the file's.
    public mutating func beginOverwrite() -> InstructionsSaveRequest? {
        guard let conflict, let draft else {
            return nil
        }
        loaded = conflict
        self.conflict = nil
        if draft == conflict.text {
            self.draft = nil
            return nil
        }
        return beginSave()
    }

    // MARK: Removing

    /// The slot's file was removed: the unsaved text is dropped and the slot is read again, for the default or the empty text.
    public mutating func didRemove() {
        loaded = nil
        draft = nil
        conflict = nil
        error = nil
    }
}
