import Foundation

public enum ArtifactFilterSuggestionMode: String {
    case command
    case value
}

public struct ArtifactFilterSuggestion: Equatable, Identifiable {
    public var mode: ArtifactFilterSuggestionMode
    public var kind: FilterTokenKind
    public var value: String
    public var title: String
    public var detail: String
    public var tokenTitle: String

    public init(mode: ArtifactFilterSuggestionMode, kind: FilterTokenKind, value: String, title: String, detail: String, tokenTitle: String) {
        self.mode = mode
        self.kind = kind
        self.value = value
        self.title = title
        self.detail = detail
        self.tokenTitle = tokenTitle
    }

    public var id: String { "\(mode.rawValue):\(kind.rawValue):\(value)" }
}

/// One value a kind can take, as a surface offers it.
public struct ArtifactFilterOption: Equatable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// What a surface still has to do after the field took a key (`TokenFilterField.handle`).
public enum TokenFilterEffect: Equatable {
    /// The field took the key and nothing follows.
    case consumed
    case highlightMoved
    /// The query or the tokens changed: filter the list again.
    case filterChanged
    /// The suggestions are now hidden: refresh them.
    case suggestionsHidden
    /// Move the list's cursor by one: -1 is up, +1 down.
    case moveList(Int)
    /// Put the cursor on the list's first match and give the keys back to the list.
    case returnToList
    /// Give the keys back to the list.
    case leave
}

/// A filter field of free text and `@kind:` tokens with suggestions: the Quest Log's and the artifact dock's. The
/// field never recomputes its suggestions by itself; the surface calls `refreshSuggestions` when it has the values.
public struct TokenFilterField: Equatable {
    /// The token prefixes this field takes.
    public let kinds: [FilterTokenKind]
    /// With no suggestion showing, ↑/↓ move the list rather than the caret.
    public let arrowsMoveList: Bool
    /// `textQuery` trims the query even when no `@` token is being typed.
    public let trimsPlainText: Bool
    /// The field is a modal's one text field, so it also takes the keys the modal would take and do nothing with
    /// (`ModalKeys`): Tab with no suggestion, ⇧Tab, ⌃J and ⌃K have no other field to move to.
    public let isOnlyModalField: Bool
    /// A disabled field takes no text, key, suggestion or focus; its chips can still be removed.
    public var isEnabled: Bool

    public private(set) var query = ""
    public private(set) var tokens: [ArtifactFilterToken] = []
    public private(set) var suggestions: [ArtifactFilterSuggestion] = []
    public private(set) var selectedSuggestionID: String?
    /// Bumped to move keyboard focus into the field.
    public private(set) var focusNonce = 0
    private var suggestionIndex = 0
    private var suggestionsHidden = false

    public static let questLog = TokenFilterField(
        kinds: [.type, .size], arrowsMoveList: false, trimsPlainText: true, isOnlyModalField: true, isEnabled: true
    )
    /// Disabled until the dock shows All, the one scope it filters.
    public static let artifacts = TokenFilterField(
        kinds: [.project, .type], arrowsMoveList: true, trimsPlainText: false, isOnlyModalField: false, isEnabled: false
    )

    private init(kinds: [FilterTokenKind], arrowsMoveList: Bool, trimsPlainText: Bool, isOnlyModalField: Bool, isEnabled: Bool) {
        self.kinds = kinds
        self.arrowsMoveList = arrowsMoveList
        self.trimsPlainText = trimsPlainText
        self.isOnlyModalField = isOnlyModalField
        self.isEnabled = isEnabled
    }

    /// The text part of the query: everything before an `@` token still being typed.
    public var textQuery: String {
        guard let trigger else {
            return trimsPlainText ? query.trimmingCharacters(in: .whitespacesAndNewlines) : query
        }
        return String(query[..<trigger.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func selectedValues(of kind: FilterTokenKind) -> Set<String> {
        Set(tokens.filter { $0.kind == kind }.map(\.value))
    }

    /// False when the field is disabled.
    @discardableResult
    public mutating func focus() -> Bool {
        guard isEnabled else {
            return false
        }
        focusNonce &+= 1
        return true
    }

    /// The typed text. A disabled field keeps none. False when the query stays as it was.
    public mutating func setQuery(_ next: String) -> Bool {
        let next = isEnabled ? next : ""
        guard query != next else {
            return false
        }
        query = next
        resetHighlight()
        return true
    }

    /// Takes a filter set elsewhere, enabled or not.
    public mutating func replace(query: String, tokens: [ArtifactFilterToken]) {
        guard self.query != query || self.tokens != tokens else {
            return
        }
        self.query = query
        self.tokens = tokens
        resetHighlight()
    }

    public mutating func removeToken(_ token: ArtifactFilterToken) {
        tokens.removeAll { $0.kind == token.kind && $0.value == token.value }
        focusNonce &+= 1
    }

    /// Takes `suggestion`, or the highlighted one. False with no `@` token being typed or nothing to take.
    @discardableResult
    public mutating func acceptSuggestion(_ suggestion: ArtifactFilterSuggestion? = nil) -> Bool {
        guard let trigger,
              let selected = suggestion ?? suggestions.first(where: { $0.id == selectedSuggestionID }) else {
            return false
        }
        switch selected.mode {
        case .command:
            query.replaceSubrange(trigger.range, with: selected.kind.command)
        case .value:
            addToken(kind: selected.kind, value: selected.value, title: selected.tokenTitle)
            query = Self.prefix(of: query, before: trigger.range)
        }
        resetHighlight()
        focusNonce &+= 1
        return true
    }

    /// False when none were showing.
    public mutating func hideSuggestions() -> Bool {
        guard !suggestions.isEmpty else {
            return false
        }
        suggestionsHidden = true
        return true
    }

    /// The field's own keys (`FilterFieldKey`, and `isOnlyModalField`'s). Nil for a press it doesn't take.
    public mutating func handle(_ press: Keymap.KeyPress) -> TokenFilterEffect? {
        guard isEnabled else {
            return nil
        }
        guard let command = FilterFieldKey.command(
            press,
            showsSuggestions: !suggestions.isEmpty,
            arrowsMoveList: arrowsMoveList,
            queryIsEmpty: query.isEmpty,
            hasChips: !tokens.isEmpty
        ) else {
            return isOnlyModalField && ModalKeys.command(for: press, in: Self.keysInTheOnlyModalField) == .consume ? .consumed : nil
        }
        switch command {
        case .moveSuggestion(let delta):
            moveSuggestion(delta: delta)
            return .highlightMoved
        case .moveList(let delta):
            return .moveList(delta)
        case .acceptSuggestion:
            return acceptSuggestion() ? .filterChanged : .consumed
        case .returnToList:
            return .returnToList
        case .removeLastChip:
            tokens.removeLast()
            return .filterChanged
        case .hideSuggestions:
            return hideSuggestions() ? .suggestionsHidden : .consumed
        case .leave:
            return .leave
        }
    }

    private static let keysInTheOnlyModalField = ModalKeyContext(focus: .line, fieldCount: 1, hasTextFields: true, submitting: false, submits: false)

    /// Rebuilds the suggestions for the `@` token being typed. `options` are the values a kind can take and `count`
    /// is how many items carry one.
    public mutating func refreshSuggestions(
        options: (FilterTokenKind) -> [ArtifactFilterOption],
        count: (FilterTokenKind, String) -> Int
    ) {
        suggestions = makeSuggestions(options: options, count: count)
        if suggestionIndex >= suggestions.count {
            suggestionIndex = 0
        }
        selectedSuggestionID = suggestions.isEmpty ? nil : suggestions[suggestionIndex].id
    }

    private func makeSuggestions(
        options: (FilterTokenKind) -> [ArtifactFilterOption],
        count: (FilterTokenKind, String) -> Int
    ) -> [ArtifactFilterSuggestion] {
        guard !suggestionsHidden, let trigger else {
            return []
        }
        let search = FuzzySearch(trigger.query)
        switch trigger.mode {
        case .command:
            return search.ranked(kinds, key: \.rawValue)
                .map { kind in
                    ArtifactFilterSuggestion(mode: .command, kind: kind, value: kind.rawValue, title: kind.command, detail: "filter", tokenTitle: "")
                }
        case .value:
            guard let kind = trigger.kind else {
                return []
            }
            let selected = selectedValues(of: kind)
            return options(kind)
                .filter { !selected.contains($0.id) }
                .filter { search.matches($0.id) || search.matches($0.title) }
                .map { option in
                    ArtifactFilterSuggestion(
                        mode: .value,
                        kind: kind,
                        value: option.id,
                        title: "\(kind.command)\(option.title)",
                        detail: String(count(kind, option.id)),
                        tokenTitle: option.title
                    )
                }
        }
    }

    private mutating func moveSuggestion(delta: Int) {
        guard !suggestions.isEmpty else {
            return
        }
        suggestionIndex = wrapped(suggestionIndex + delta, count: suggestions.count)
        selectedSuggestionID = suggestions[suggestionIndex].id
    }

    private mutating func addToken(kind: FilterTokenKind, value: String, title: String) {
        guard kinds.contains(kind),
              !value.isEmpty,
              !tokens.contains(where: { $0.kind == kind && $0.value == value }) else {
            return
        }
        tokens.append(ArtifactFilterToken(kind: kind, value: value, title: title))
    }

    private mutating func resetHighlight() {
        suggestionIndex = 0
        suggestionsHidden = false
    }

    private struct Trigger {
        var mode: ArtifactFilterSuggestionMode
        var kind: FilterTokenKind?
        var query: String
        var range: Range<String.Index>
    }

    /// The `@` token being typed at the end of the query, when it names one of `kinds` (or is a bare `@`).
    private var trigger: Trigger? {
        guard isEnabled,
              !query.isEmpty,
              query.last?.isWhitespace != true else {
            return nil
        }
        let start = query.lastIndex(where: \.isWhitespace)
            .map { query.index(after: $0) }
            ?? query.startIndex
        let range = start..<query.endIndex
        let fragment = String(query[range])
        guard fragment.hasPrefix("@") else {
            return nil
        }
        let body = fragment.dropFirst()
        if let colonIndex = body.firstIndex(of: ":") {
            let command = String(body[..<colonIndex])
            guard let kind = FilterTokenKind(rawValue: command), kinds.contains(kind) else {
                return nil
            }
            let valueStart = body.index(after: colonIndex)
            return Trigger(mode: .value, kind: kind, query: String(body[valueStart...]), range: range)
        }
        return Trigger(mode: .command, kind: nil, query: String(body), range: range)
    }

    private static func prefix(of query: String, before range: Range<String.Index>) -> String {
        var prefix = String(query[..<range.lowerBound])
        while prefix.last?.isWhitespace == true {
            prefix.removeLast()
        }
        return prefix.isEmpty ? "" : "\(prefix) "
    }
}
