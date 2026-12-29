import AppKit
import Observation
import QuestmasterCore

/// The Quest Log's filter field: free text plus `@type:` and `@size:` tokens with suggestions. The tokens narrow the
/// list along with the text; the project column (`QuestLogStore`) picks the projects. The field's state and keys are the
/// artifact filter's too (`TokenFilterField`, `FilterBar`).
@Observable
@MainActor
final class QuestLogFilter {
    private var field = TokenFilterField.questLog
    private var tracker = TrackerSnapshot(repos: [])

    /// The filter changed: re-sync the list.
    @ObservationIgnored var onChange: (() -> Void)?
    /// The list's cursor moves: ⌃p and ⌃n with no suggestion open, and Return, which moves it to the first quest.
    @ObservationIgnored var onMoveSelection: ((ListCommand) -> Void)?
    /// The keys go back to the list: Esc or Return with no suggestion open. The filter stays; the next Esc closes the log.
    @ObservationIgnored var onLeave: (() -> Void)?

    var query: String { field.query }
    var tokens: [ArtifactFilterToken] { field.tokens }
    var suggestions: [ArtifactFilterSuggestion] { field.suggestions }
    var selectedSuggestionID: String? { field.selectedSuggestionID }
    /// Bumped to move keyboard focus into the field.
    var focusNonce: Int { field.focusNonce }

    /// The text and tag selections the list keeps.
    var search: QuestListFilter {
        QuestListFilter(text: field.textQuery, types: field.selectedValues(of: .type), sizes: field.selectedValues(of: .size))
    }

    func update(tracker: TrackerSnapshot) {
        self.tracker = tracker
        refreshSuggestions()
    }

    func focus() {
        updateField { $0.focus() }
    }

    /// A click on a project or a quest takes the keys from the field.
    func leave() {
        onLeave?()
    }

    func setQuery(_ next: String) {
        guard updateField({ $0.setQuery(next) }) else {
            return
        }
        changed()
    }

    func removeToken(_ token: ArtifactFilterToken) {
        updateField { $0.removeToken(token) }
        changed()
    }

    @discardableResult
    func acceptSuggestion(_ suggestion: ArtifactFilterSuggestion? = nil) -> Bool {
        guard updateField({ $0.acceptSuggestion(suggestion) }) else {
            return false
        }
        changed()
        return true
    }

    /// The field's own keys (each press from `CommandTextField`). True when the filter took the press. With no suggestion
    /// open, ↑/↓ are the caret's, since the list moves with j and k; ⌃p and ⌃n still move the list.
    func handleCommand(_ press: Keymap.KeyPress) -> Bool {
        guard let effect = updateField({ $0.handle(press) }) else {
            return false
        }
        apply(effect)
        return true
    }

    private func apply(_ effect: TokenFilterEffect) {
        switch effect {
        case .consumed, .highlightMoved:
            break
        case .filterChanged:
            changed()
        case .suggestionsHidden:
            refreshSuggestions()
        case .moveList(let delta):
            onMoveSelection?(.move(delta > 0 ? 1 : -1))
        case .returnToList:
            onMoveSelection?(.jumpToTop)
            onLeave?()
        case .leave:
            onLeave?()
        }
    }

    private func changed() {
        refreshSuggestions()
        onChange?()
    }

    private func refreshSuggestions() {
        updateField {
            $0.refreshSuggestions(options: options(for:), count: { quests(tagged: $0, with: $1).count })
        }
    }

    /// Runs one step on a copy and assigns it back, so a step that changes nothing does not notify the view.
    @discardableResult
    private func updateField<Result>(_ step: (inout TokenFilterField) -> Result) -> Result {
        var next = field
        let result = step(&next)
        field = next
        return result
    }

    private func options(for kind: FilterTokenKind) -> [ArtifactFilterOption] {
        switch kind {
        case .size:
            QuestSize.allCases.map { ArtifactFilterOption(id: $0.rawValue, title: $0.rawValue) }
        case .type:
            QuestTagType.allCases.map { ArtifactFilterOption(id: $0.rawValue, title: $0.displayName) }
        case .project:
            []
        }
    }

    /// The quests that carry a tag, as the suggestion's count.
    private func quests(tagged kind: FilterTokenKind, with value: String) -> [QuestItem] {
        tracker.quests.filter { quest in
            kind == .size ? quest.size == value : quest.types.contains(value)
        }
    }
}
