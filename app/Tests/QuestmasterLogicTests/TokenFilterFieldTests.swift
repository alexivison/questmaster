import Foundation
import QuestmasterCore
import Testing

/// The state and steps the Quest Log's and the artifact dock's filter fields share (`TokenFilterField`), in both
/// configurations. The artifact field is enabled here, as the dock enables it under All, unless a test says otherwise.
struct TokenFilterFieldTests {
    @Test static func theTwoConfigurations() {
        let quest = TokenFilterField.questLog
        expect(quest.kinds == [.type, .size], "the Quest Log takes @type and @size")
        expect(!quest.arrowsMoveList, "the Quest Log's arrows are the caret's")
        expect(quest.trimsPlainText, "the Quest Log trims plain text")
        expect(quest.isOnlyModalField, "the Quest Log's filter is its modal's one field")
        expect(quest.isEnabled, "the Quest Log's filter is always on")

        let dock = TokenFilterField.artifacts
        expect(dock.kinds == [.project, .type], "the artifact filter takes @project and @type")
        expect(dock.arrowsMoveList, "the artifact filter's arrows move the list")
        expect(!dock.trimsPlainText, "the artifact filter keeps plain text as typed")
        expect(!dock.isOnlyModalField, "the dock is no modal")
        expect(!dock.isEnabled, "the artifact filter is off until the dock shows All")
    }

    @Test static func typingSetsTheQueryAndTheSurfaceRefreshesTheSuggestions() {
        for var field in both {
            expect(field.setQuery("@"), "a new query should count as a change")
            expect(field.suggestions.isEmpty, "the field should not refresh by itself")
            refresh(&field)
            expect(field.suggestions.count == 2, "a bare @ should list both kinds")
            expect(field.selectedSuggestionID == field.suggestions.first?.id, "the first suggestion should be highlighted")
            expect(!field.setQuery("@"), "the same query should not count as a change")
        }
    }

    @Test static func aBareAtListsTheFieldsKindsAsCommands() {
        let quest = typed("@", into: .questLog)
        expect(quest.suggestions.map(\.title) == ["@type:", "@size:"], "the Quest Log's commands")
        expect(quest.suggestions.map(\.id) == ["command:type:type", "command:size:size"], "command ids")
        expect(quest.suggestions.allSatisfy { $0.detail == "filter" && $0.tokenTitle.isEmpty }, "a command says filter and names no chip")
        expect(typed("@", into: enabledArtifacts).suggestions.map(\.title) == ["@project:", "@type:"], "the artifact filter's commands")
        expect(typed("word @si", into: .questLog).suggestions.map(\.title) == ["@size:"], "a command is matched after other words")
        expect(typed("@pr", into: enabledArtifacts).suggestions.map(\.title) == ["@project:"], "a partial command is matched")
    }

    @Test static func anotherFieldsKindIsPlainText() {
        let quest = typed("a @project:", into: .questLog)
        expect(quest.suggestions.isEmpty, "the Quest Log offers no projects")
        expect(quest.textQuery == "a @project:", "@project: is text to the Quest Log")
        let dock = typed("a @size:", into: enabledArtifacts)
        expect(dock.suggestions.isEmpty, "the artifact filter offers no sizes")
        expect(dock.textQuery == "a @size:", "@size: is text to the artifact filter")
    }

    @Test static func noSuggestionsWithoutATokenBeingTyped() {
        for base in both {
            for query in ["", "word", "@type:bug ", "a@type:", "@x:y"] {
                expect(typed(query, into: base).suggestions.isEmpty, "\(query.debugDescription) has no token being typed")
            }
            expect(typed("@type:zzz", into: base).suggestions.isEmpty, "a value nothing matches has no suggestion")
        }
    }

    @Test static func valueSuggestionsAreTheOptionsNotYetTaken() throws {
        for base in both {
            var field = typed("@type:", into: base)
            let first = try field.suggestions.at(0)
            expect(field.suggestions.map(\.value) == ["bug", "feature"], "every option should be offered")
            expect(first.title == "@type:Bug", "the title is the command and the option's title")
            expect(first.tokenTitle == "Bug", "the chip takes the option's title")
            expect(first.detail == "3", "the detail is the surface's count")
            expect(typed("@type:FEAT", into: base).suggestions.map(\.value) == ["feature"], "the typed value should narrow the options")

            expect(field.acceptSuggestion(first), "the value should be taken")
            type("@type:", into: &field)
            expect(field.suggestions.map(\.value) == ["feature"], "a taken value should not be offered again")
        }
    }

    @Test static func aValueIsMatchedByItsIDOrItsTitle() {
        for base in both {
            let field = typed("@type:zz", into: base, options: { _ in [
                ArtifactFilterOption(id: "zz-id", title: "Other"),
                ArtifactFilterOption(id: "plain", title: "Fizz buzz"),
                ArtifactFilterOption(id: "none", title: "Nothing"),
            ] })
            expect(field.suggestions.map(\.value) == ["zz-id", "plain"], "either the id or the title should match")
        }
    }

    @Test static func suggestionKeysMoveTheHighlightAndWrap() throws {
        for base in both {
            var field = typed("@", into: base)
            let ids = field.suggestions.map(\.id)
            let steps: [(Keymap.KeyPress, Int)] = [(down, 1), (down, 0), (up, 1), (controlN, 0), (controlP, 1)]
            for (press, index) in steps {
                let effect = field.handle(press)
                expect(effect == .highlightMoved, "a suggestion key should move the highlight")
                let id = try ids.at(index)
                expect(field.selectedSuggestionID == id, "the highlight should wrap round the two")
            }
        }
    }

    @Test static func theHighlightOutlivesARefreshUnlessItFallsOffTheEnd() throws {
        for base in both {
            var field = typed("@type:", into: base)
            _ = field.handle(down)
            refresh(&field)
            expect(field.selectedSuggestionID == "value:type:feature", "a refresh should keep the highlight")
            refresh(&field, options: { _ in [ArtifactFilterOption(id: "bug", title: "Bug")] })
            expect(field.selectedSuggestionID == "value:type:bug", "a highlight past the end should go to the first")
        }
    }

    @Test static func typingPutsTheHighlightBackOnTheFirst() {
        for base in both {
            var field = typed("@", into: base)
            _ = field.handle(down)
            type("@t", into: &field)
            expect(field.selectedSuggestionID == field.suggestions.first?.id, "a new query should highlight the first")
        }
    }

    @Test static func arrowsWithNoSuggestionMoveOnlyTheArtifactList() {
        var quest = typed("word", into: .questLog)
        let questUp = quest.handle(up)
        let questDown = quest.handle(down)
        expect(questUp == nil && questDown == nil, "the Quest Log leaves the arrows to the caret")

        var dock = typed("word", into: enabledArtifacts)
        let dockUp = dock.handle(up)
        let dockDown = dock.handle(down)
        expect(dockUp == .moveList(-1) && dockDown == .moveList(1), "the artifact filter moves its list")
    }

    @Test static func controlPAndControlNWithNoSuggestionMoveBothLists() {
        for var field in both {
            let previous = field.handle(controlP)
            let next = field.handle(controlN)
            expect(previous == .moveList(-1) && next == .moveList(1), "⌃p and ⌃n should move the list")
        }
    }

    @Test static func tabAndReturnTakeAShownSuggestion() {
        for base in both {
            for press in [tab, enter, keypadEnter, commandEnter] {
                var field = typed("@", into: base)
                let effect = field.handle(press)
                expect(effect == .filterChanged, "the press should take the suggestion")
                expect(field.query == base.kinds.first?.command, "the first suggestion should be taken")
                expect(field.focusNonce == 1, "taking a suggestion should keep the field focused")
            }
        }
    }

    @Test static func returnWithNoSuggestionReturnsToTheList() {
        for base in both {
            for press in [enter, keypadEnter, commandEnter] {
                var field = typed("word", into: base)
                let effect = field.handle(press)
                expect(effect == .returnToList, "Return should return to the list")
                expect(field.query == "word", "the filter stays")
            }
        }
    }

    @Test static func aSuggestionLeftShowingWithNoTokenTakesNothing() {
        for base in both {
            var field = typed("@", into: base)
            field.replace(query: "word", tokens: [])
            let effect = field.handle(tab)
            expect(effect == .consumed, "the press is the field's though there is nothing to take")
            expect(field.query == "word", "the query should stay")
            expect(field.focusNonce == 0, "nothing was taken")
        }
    }

    @Test static func backspaceInAnEmptyFieldDropsTheLastChip() {
        for base in both {
            var field = base
            field.replace(query: "", tokens: [chip(.type, "bug"), chip(.type, "feature")])
            let effect = field.handle(backspace)
            expect(effect == .filterChanged, "Backspace should change the filter")
            expect(field.tokens == [chip(.type, "bug")], "the last chip should go")
            expect(field.focusNonce == 0, "the field already has the keys")

            type("word", into: &field)
            let inText = field.handle(backspace)
            expect(inText == nil, "Backspace in text should delete a character")
            field.replace(query: "", tokens: [])
            let withNoChip = field.handle(backspace)
            expect(withNoChip == nil, "Backspace with no chip is the text system's")
        }
    }

    @Test static func escHidesTheSuggestionsThenLeaves() {
        for base in both {
            for press in [escape, controlBracket] {
                var field = typed("@", into: base)
                let first = field.handle(press)
                expect(first == .suggestionsHidden, "the first Esc should hide the suggestions")
                refresh(&field)
                expect(field.suggestions.isEmpty && field.selectedSuggestionID == nil, "they should stay hidden")
                let second = field.handle(press)
                expect(second == .leave, "the next Esc should leave the field")
                expect(field.query == "@", "the filter stays")

                type("@t", into: &field)
                expect(!field.suggestions.isEmpty, "typing should show them again")
            }
        }
    }

    @Test static func hidingWithNothingShowingDoesNothing() {
        for base in both {
            var field = typed("word", into: base)
            expect(!field.hideSuggestions(), "nothing was showing")
            type("word @", into: &field)
            expect(!field.suggestions.isEmpty, "the next token should still be suggested")
            expect(field.hideSuggestions(), "they were showing")
        }
    }

    @Test static func onlyTheQuestLogTakesTheModalsDeadKeys() {
        let dead = [tab, shiftTab, controlJ, controlK, shiftCommandH, shiftCommandJ, shiftCommandK, shiftCommandL]
        for press in dead {
            var quest = typed("word", into: .questLog)
            let questEffect = quest.handle(press)
            expect(questEffect == .consumed, "the Quest Log should take \(press)")
            var dock = typed("word", into: enabledArtifacts)
            let dockEffect = dock.handle(press)
            expect(dockEffect == nil, "the dock should leave \(press)")
        }
    }

    @Test static func otherKeysBelongToTheText() {
        for base in both {
            for press in [letter("j"), letter("k"), letter("a"), shiftEnter, optionUp] {
                var field = typed("@", into: base)
                let effect = field.handle(press)
                expect(effect == nil, "\(press) should be the text system's")
                expect(field.query == "@", "the field should not change the query")
            }
        }
    }

    @Test static func takingACommandReplacesTheTokenBeingTyped() throws {
        for base in both {
            var field = typed("word  @ty", into: base)
            expect(field.acceptSuggestion(), "the highlighted command should be taken")
            expect(field.query == "word  @type:", "only the token should be replaced")
            expect(field.tokens.isEmpty, "a command adds no chip")
            expect(field.focusNonce == 1, "the field should keep the keys")
        }
    }

    @Test static func takingAValueAddsAChipAndKeepsTheTextBeforeIt() throws {
        for base in both {
            var field = typed("word  @type:fe", into: base)
            expect(field.acceptSuggestion(), "the highlighted value should be taken")
            expect(field.tokens == [chip(.type, "feature", title: "Feature")], "the value should become a chip")
            expect(field.query == "word ", "the text before the token should keep one space")
            expect(field.focusNonce == 1, "the field should keep the keys")

            type("@type:", into: &field)
            expect(field.acceptSuggestion(), "a second value")
            expect(field.query.isEmpty, "a token alone should leave the field empty")
            expect(field.tokens.map(\.value) == ["feature", "bug"], "chips keep the order they were taken in")
        }
    }

    @Test static func aClickedSuggestionWinsOverTheHighlightedOne() throws {
        for base in both {
            var field = typed("@type:", into: base)
            let second = try field.suggestions.at(1)
            expect(field.acceptSuggestion(second), "the clicked value should be taken")
            expect(field.tokens.map(\.value) == ["feature"], "the clicked value, not the highlighted one")
        }
    }

    @Test static func aChipIsNeverAddedTwiceOrEmptyOrOfAnotherKind() {
        for base in both {
            let foreign: FilterTokenKind = base.kinds.contains(.size) ? .project : .size
            let refused = [value(.type, "bug"), value(.type, ""), value(foreign, "x")]
            for suggestion in refused {
                var field = base
                field.replace(query: "@type:", tokens: [chip(.type, "bug")])
                expect(field.acceptSuggestion(suggestion), "the token being typed is still taken")
                expect(field.tokens == [chip(.type, "bug")], "\(suggestion.id) should add no chip")
                expect(field.query.isEmpty, "the token should be gone from the query")
            }
        }
    }

    @Test static func takingNeedsATokenBeingTypedAndSomethingToTake() {
        for base in both {
            var plain = typed("word", into: base)
            expect(!plain.acceptSuggestion(value(.type, "bug")), "there is no token to replace")
            var none = typed("@type:zzz", into: base)
            expect(!none.acceptSuggestion(), "nothing is highlighted")
            expect(none.tokens.isEmpty && none.query == "@type:zzz", "nothing should change")
        }
    }

    @Test static func clickingAChipRemovesItAndFocusesTheField() {
        for base in both + [.artifacts] {
            var field = base
            field.replace(query: "word", tokens: [chip(.type, "bug"), chip(.type, "feature")])
            field.removeToken(chip(.type, "bug", title: "another title"))
            expect(field.tokens == [chip(.type, "feature")], "the chip goes by its kind and value")
            expect(field.query == "word", "the text stays")
            expect(field.focusNonce == 1, "the field should take the keys")
        }
    }

    @Test static func removingAChipKeepsHiddenSuggestionsHidden() {
        for base in both {
            var field = typed("@type:", into: base)
            _ = field.hideSuggestions()
            field.removeToken(chip(.type, "bug"))
            refresh(&field)
            expect(field.suggestions.isEmpty, "only typing shows them again")
        }
    }

    @Test static func textQueryIsTheTextBeforeTheToken() {
        for base in both {
            expect(typed("  two words  @type:b", into: base).textQuery == "two words", "text before a token is trimmed")
            expect(typed("@", into: base).textQuery.isEmpty, "a token alone is no text")
        }
    }

    @Test static func onlyTheQuestLogTrimsPlainText() {
        expect(typed("  word ", into: .questLog).textQuery == "word", "the Quest Log trims")
        expect(typed("  word ", into: enabledArtifacts).textQuery == "  word ", "the artifact filter keeps it as typed")
    }

    @Test static func selectedValuesAreOneKindsChips() {
        var field = TokenFilterField.questLog
        field.replace(query: "", tokens: [chip(.type, "bug"), chip(.size, "S"), chip(.type, "feature")])
        expect(field.selectedValues(of: .type) == ["bug", "feature"], "the types")
        expect(field.selectedValues(of: .size) == ["S"], "the sizes")
    }

    @Test static func focusBumpsTheNonce() {
        for var field in both {
            expect(field.focus(), "an enabled field takes focus")
            expect(field.focusNonce == 1, "each request should bump the nonce")
        }
    }

    @Test static func aFilterSetElsewhereStartsTheHighlightOver() {
        for base in both + [.artifacts] {
            var field = base
            field.replace(query: "@", tokens: [chip(.type, "bug")])
            expect(field.query == "@" && field.tokens == [chip(.type, "bug")], "the filter should be taken, enabled or not")
            expect(field.focusNonce == 0, "it should not move focus")
        }
        for base in both {
            var field = typed("@", into: base)
            _ = field.handle(down)
            field.replace(query: "@", tokens: [])
            refresh(&field)
            expect(field.selectedSuggestionID == field.suggestions.last?.id, "the same filter should keep the highlight")
            _ = field.hideSuggestions()
            field.replace(query: "@", tokens: [chip(.type, "bug")])
            refresh(&field)
            expect(field.selectedSuggestionID == field.suggestions.first?.id, "a new one should show and highlight the first")
        }
    }

    @Test static func aDisabledFieldTakesNoTextKeySuggestionOrFocus() {
        var field = TokenFilterField.artifacts
        expect(!field.setQuery("word"), "it keeps no text, so nothing changed")
        expect(!field.focus() && field.focusNonce == 0, "it takes no focus")
        field.replace(query: "@", tokens: [chip(.type, "bug")])
        refresh(&field)
        expect(field.suggestions.isEmpty, "it suggests nothing")
        expect(!field.acceptSuggestion(value(.type, "feature")), "it takes no suggestion")
        for press in [up, controlN, enter, escape, backspace, tab] {
            let effect = field.handle(press)
            expect(effect == nil, "it should leave \(press)")
        }
        expect(field.textQuery == "@", "its query is all text")
    }

    @Test static func disablingAFieldKeepsItsFilterUntilTextIsSet() {
        var field = typed("word @", into: enabledArtifacts)
        field.replace(query: "word @", tokens: [chip(.type, "bug")])
        field.isEnabled = false
        expect(field.query == "word @" && field.tokens.count == 1, "the filter stays")
        refresh(&field)
        expect(field.suggestions.isEmpty, "the suggestions go with the next refresh")
        expect(field.setQuery("more"), "setting text should empty it")
        expect(field.query.isEmpty && field.tokens.count == 1, "the chips stay")
    }

    // MARK: - Fixtures

    private static var enabledArtifacts: TokenFilterField {
        var field = TokenFilterField.artifacts
        field.isEnabled = true
        return field
    }

    private static var both: [TokenFilterField] { [.questLog, enabledArtifacts] }

    private static func standardOptions(_ kind: FilterTokenKind) -> [ArtifactFilterOption] {
        [ArtifactFilterOption(id: "bug", title: "Bug"), ArtifactFilterOption(id: "feature", title: "Feature")]
    }

    private static func refresh(_ field: inout TokenFilterField, options: (FilterTokenKind) -> [ArtifactFilterOption] = standardOptions) {
        field.refreshSuggestions(options: options, count: { _, _ in 3 })
    }

    /// What a surface does with typed text: sets it, then refreshes.
    private static func type(_ query: String, into field: inout TokenFilterField, options: (FilterTokenKind) -> [ArtifactFilterOption] = standardOptions) {
        _ = field.setQuery(query)
        refresh(&field, options: options)
    }

    private static func typed(_ query: String, into base: TokenFilterField, options: (FilterTokenKind) -> [ArtifactFilterOption] = standardOptions) -> TokenFilterField {
        var field = base
        type(query, into: &field, options: options)
        return field
    }

    private static func chip(_ kind: FilterTokenKind, _ value: String, title: String? = nil) -> ArtifactFilterToken {
        ArtifactFilterToken(kind: kind, value: value, title: title ?? value)
    }

    private static func value(_ kind: FilterTokenKind, _ value: String) -> ArtifactFilterSuggestion {
        ArtifactFilterSuggestion(mode: .value, kind: kind, value: value, title: value, detail: "", tokenTitle: value)
    }

    private static func press(_ keyCode: UInt16, _ character: String?, _ modifiers: Set<Keymap.Modifier> = []) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static let up = press(126, "")
    private static let down = press(125, "")
    private static let optionUp = press(126, "", [.option])
    private static let controlP = press(35, "p", [.control])
    private static let controlN = press(45, "n", [.control])
    private static let controlJ = press(38, "j", [.control])
    private static let controlK = press(40, "k", [.control])
    private static let controlBracket = press(33, "[", [.control])
    private static let tab = press(48, "\t")
    private static let shiftTab = press(48, "\t", [.shift])
    private static let enter = press(36, "\r")
    private static let keypadEnter = press(76, "\r")
    private static let commandEnter = press(36, "\r", [.command])
    private static let shiftEnter = press(36, "\r", [.shift])
    private static let backspace = press(51, nil)
    private static let escape = press(53, "\u{1b}")

    /// Shift shows in the character it types, so ⇧⌘H is a ⌘ press of "H".
    private static let shiftCommandH = press(4, "H", [.command, .shift])
    private static let shiftCommandJ = press(38, "J", [.command, .shift])
    private static let shiftCommandK = press(40, "K", [.command, .shift])
    private static let shiftCommandL = press(37, "L", [.command, .shift])

    private static func letter(_ character: String) -> Keymap.KeyPress {
        press(["a": 0, "j": 38, "k": 40][character] ?? 0, character)
    }
}
