import Foundation
import QuestmasterCore
import Testing

struct ColorFieldTests {
    @Test static func startsOnTheSelectedColourWithNoneFirst() {
        let model = ColorFieldModel(selected: " Orange ")
        expect(model.colors.first == NewSessionFormModel.noColor, "no colour should be the first option")
        expect(model.colors == NewSessionFormModel.defaultColors, "the colours should be the palette's own list")
        expect(model.selectedColor == "orange" && model.text == "orange", "the field should start on the colour's name, lowercase")
        expect(model.mode == .select && !model.showsSuggestions, "the field should start in SELECT with no list")
        let none = ColorFieldModel(selected: "")
        expect(none.selectedColor.isEmpty && none.text == "none", "no colour should read none")
        let unknown = ColorFieldModel(selected: "chartreuse")
        expect(unknown.selectedColor.isEmpty, "an unknown colour should fall back to none")
    }

    @Test static func typingFiltersTheNames() {
        var model = ColorFieldModel(selected: "orange")
        model.type("e")
        expect(model.mode == .search, "typing should search")
        expect(model.matches.contains(NewSessionFormModel.noColor) && model.matches.contains("blue") && !model.matches.contains("pink"), "typing should match names containing the text")
        model.type("TEA")
        expect(Array(model.matches.prefix(3)) == ["teal", "bright-teal", "dark-teal"], "matching should ignore case, and a hue's name finds its bright and dark versions after it: \(model.matches)")
        model.type("vlt")
        expect(model.matches == ["violet", "bright-violet", "dark-violet"], "colour names should accept nonadjacent characters: \(model.matches)")
        model.type("")
        expect(model.matches == model.colors, "an empty search should browse every colour")
        model.type("violet")
        expect(model.matches == ["violet", "bright-violet", "dark-violet"], "a whole name should filter to that colour and its shades")
        model.type("bright-vio")
        expect(model.matches == ["bright-violet"], "a shade's name should filter to that shade: \(model.matches)")
        model.type("dark")
        expect(model.matches.prefix(3) == ["dark-blue", "dark-green", "dark-yellow"] && model.matches.count >= 14 && model.matches.prefix(14).allSatisfy { $0.hasPrefix("dark-") }, "dark should list the dark shades first: \(model.matches)")
        model.type("zzz")
        expect(model.matches.isEmpty && !model.showsSuggestions, "no match should show no list")
    }

    @Test static func movingPreviewsAndScrollsTheList() {
        var model = ColorFieldModel(colors: ["", "blue", "green", "yellow", "red"], selected: "blue")
        model.startSearch(.editCurrent)
        expect(model.showsSuggestions && model.highlightedColor == "blue", "editing should open the list on the selected colour")
        expect(model.visibleMatches == ["blue", "green", "yellow"], "the list should show three rows from the selection")
        expect(model.swatchColor == "blue", "browsing should highlight, and show, the selection")
        model.moveHighlight(1)
        model.moveHighlight(1)
        model.moveHighlight(1)
        expect(model.highlightedColor == "red" && model.swatchColor == "red", "the swatch should preview the highlighted colour")
        expect(model.visibleMatches == ["green", "yellow", "red"] && model.visibleHighlightIndex == 2, "the list should scroll to keep the highlight in view")
        model.moveHighlight(1)
        expect(model.highlightedColor == "" && model.visibleMatches == ["", "blue", "green"], "moving past the last colour should wrap to none at the top")
        expect(model.selectedColor == "blue", "moving should not change the selection")
    }

    @Test static func typingRanksAndHighlightsTheBestMatch() {
        var model = ColorFieldModel(selected: "orange")
        model.startSearch(.seed("r"))
        model.type("red")
        expect(model.matches.first == "red" && model.highlightedColor == "red", "red should come first and be highlighted")
        expect(model.swatchColor == "red", "the swatch should preview the best match")
        model.type("re")
        expect(model.matches.first == "red", "re should list the prefix match first: \(model.matches)")
        expect(try #require(model.matches.firstIndex(of: "green")) < #require(model.matches.firstIndex(of: "orange")), "re should list substring matches before fuzzy ones: \(model.matches)")
        expect(try #require(model.matches.firstIndex(of: "green")) < #require(model.matches.firstIndex(of: "bright-green")), "a hue should come before its shades: \(model.matches)")
        model.type("o")
        expect(model.matches.first == "orange", "prefix matches should come before the rest: \(model.matches)")
        expect(try #require(model.matches.firstIndex(of: NewSessionFormModel.noColor)) < #require(model.matches.firstIndex(of: "yellow")), "the rest should keep palette order: \(model.matches)")
        expect(model.highlightedColor == "orange", "the best match should be highlighted")
    }

    @Test static func browsingTheStartingTextHighlightsTheCurrentColour() {
        var model = ColorFieldModel(selected: "teal")
        model.startSearch(.editCurrent)
        expect(model.matches == model.colors, "editing the name should browse every colour")
        expect(model.highlightedColor == "teal" && model.visibleMatches.contains("teal"), "browsing should highlight the current colour")
        model.type("")
        expect(model.highlightedColor == "teal", "an emptied search should browse from the current colour")
        model.type("teal")
        expect(model.highlightedColor == "teal" && model.matches == model.colors, "retyping the starting text should browse again")
    }

    @Test static func pickingSelectsAndReturnsToSelect() {
        var model = ColorFieldModel(selected: "orange")
        model.startSearch(.seed("teal"))
        expect(model.matches.first == "teal" && model.highlightedColor == "teal", "precondition: teal first, then its shades: \(model.matches)")
        expect(model.pick(), "the highlighted colour should be picked")
        expect(model.selectedColor == "teal" && model.text == "teal", "picking should select the colour and show its name")
        expect(model.mode == .select && !model.showsSuggestions, "picking should return to SELECT")
        expect(!model.pick(), "nothing should be picked with no list")
        model.startSearch(.seed(""))
        expect(model.visibleMatches == ["teal", "sky", "indigo"], "an emptied search should browse from the current colour")
        model.pick(visibleRow: 1)
        expect(model.selectedColor == "sky", "a click should pick that row")
    }

    @Test static func cyclingWrapsWithoutTheList() {
        var model = ColorFieldModel(selected: "")
        model.cycle(-1)
        expect(model.selectedColor == NewSessionFormModel.defaultColors.last, "cycling back from none should wrap to the last colour")
        model.cycle(1)
        model.cycle(1)
        expect(model.selectedColor == "blue" && model.mode == .select && !model.showsSuggestions, "cycling should move through the colours without the list")
    }

    @Test static func endingASearchRestoresTheName() {
        var model = ColorFieldModel(selected: "gold")
        model.startSearch(.seed("x"))
        model.endSearch()
        expect(model.text == "gold" && model.mode == .select && model.selectedColor == "gold", "Esc should restore the name and keep the colour")
    }

    /// ⌥←/⌥→ cycle in both states. ←/→ are the modal's select keys (`ModalKeysTests`), and the rest of the colour's keys
    /// are the shared picker's.
    @Test static func cycleKeysAreTheColoursOwn() {
        expect(ColorFieldModel.optionCycleDelta(Keymap.KeyPress(keyCode: 123, character: nil, modifiers: [.option])) == -1 && ColorFieldModel.optionCycleDelta(Keymap.KeyPress(keyCode: 124, character: nil, modifiers: [.option])) == 1, "⌥←/⌥→ should cycle")
        expect(ColorFieldModel.optionCycleDelta(Keymap.KeyPress(keyCode: 123, character: nil, modifiers: [])) == nil, "plain ← is not the colour's own key")
        expect(ColorFieldModel.optionCycleDelta(Keymap.KeyPress(keyCode: 124, character: nil, modifiers: [.command])) == nil, "⌘ keys should not cycle")
    }

    /// The shared commands move the colour through its own model: a search previews the highlight, Tab or
    /// Return picks it, and Esc shows the selected colour again.
    @Test static func sharedPickerCommandsApplyToTheColour() {
        var model = ColorFieldModel(colors: ["", "blue", "green", "yellow", "red"], selected: "blue")
        model.apply(.startSearch(.editCurrent))
        expect(model.showsSuggestions && model.highlightedColor == "blue", "startSearch should open the list on the selection")
        model.apply(.moveHighlight(1))
        expect(model.highlightedColor == "green" && model.swatchColor == "green", "moveHighlight should move and preview the highlight")
        model.apply(.pick)
        expect(model.selectedColor == "green" && model.mode == .select, "pick should select the highlighted colour")
        model.apply(.startSearch(.seed("y")))
        model.apply(.restore)
        expect(model.selectedColor == "green" && model.text == "green" && model.mode == .select, "restore should show the selected colour again")
    }

    @Test static func savingMidSearchTakesTheHighlightedColour() {
        var model = ColorFieldModel(selected: "blue")
        model.startSearch(.seed("red"))
        expect(model.swatchColor == "red" && model.selectedColor == "blue", "precondition: the swatch previews red over the saved blue")
        model.commitPendingPick()
        expect(model.selectedColor == "red" && model.mode == .select, "saving mid-search should take the previewed colour")
        model.commitPendingPick()
        expect(model.selectedColor == "red", "with no search, saving keeps the selection")
        var unmatched = ColorFieldModel(selected: "blue")
        unmatched.startSearch(.seed("zzz"))
        unmatched.commitPendingPick()
        expect(unmatched.selectedColor == "blue", "a search with no match keeps the selection")
    }

    @Test static func sessionSaveTakesThePendingPickAndSaysNoneWhenCleared() {
        var untouched = ColorFieldModel(selected: "chartreuse")
        expect(untouched.commitForSessionSave(initialColor: "chartreuse") == "chartreuse", "an untouched colour the palette doesn't list should keep its raw value")
        var searching = ColorFieldModel(selected: "blue")
        searching.startSearch(.seed("red"))
        expect(searching.commitForSessionSave(initialColor: "blue") == "red" && searching.mode == .select, "saving mid-search should take the previewed colour")
        var cleared = ColorFieldModel(colors: ["", "blue"], selected: "blue")
        cleared.cycle(1)
        expect(cleared.commitForSessionSave(initialColor: "blue") == "none", "a cleared colour should save as none")
    }

    @Test static func projectSaveKeepsAnUntouchedColourAndSavesAClearedOneAsEmpty() {
        var untouched = ColorFieldModel(selected: "chartreuse")
        expect(untouched.commitForProjectSave(initialColor: "chartreuse") == "chartreuse", "an untouched colour the palette doesn't list should keep its raw value")
        var searching = ColorFieldModel(selected: "blue")
        searching.startSearch(.seed("red"))
        expect(searching.commitForProjectSave(initialColor: "blue") == "red" && searching.mode == .select, "saving mid-search should take the previewed colour")
        var cleared = ColorFieldModel(colors: ["", "blue"], selected: "blue")
        cleared.cycle(1)
        expect(cleared.commitForProjectSave(initialColor: "blue") == "", "a cleared colour should save as the empty string")
    }

    @Test static func pickerListWindowFollowsTheHighlight() {
        var window = PickerListWindow(visibleRows: 3)
        let items = Array(0..<6)
        window.reset(highlighting: 5, count: items.count)
        expect(window.visible(items) == [3, 4, 5] && window.visibleHighlightIndex == 2 && !window.moved, "a highlight near the end should show the last full screen")
        window.move(1, count: items.count)
        expect(window.highlighted(items) == 0 && window.visible(items) == [0, 1, 2] && window.moved, "moving past the end should wrap to the top")
        window.move(-1, count: items.count)
        expect(window.highlighted(items) == 5 && window.visible(items) == [3, 4, 5], "moving up from the top should wrap to the end")
        window.reset(highlighting: 9, count: 2)
        expect(window.highlightedIndex == 1, "a reset should clamp to the list")
    }

    @Test static func caretFollowsTheModeOnlyWhileFocused() {
        expect(PickerFieldMode.caretChange(from: .select, to: .search, fieldFocused: true) == .intoText, "a search should put the caret in the text")
        expect(PickerFieldMode.caretChange(from: .search, to: .select, fieldFocused: true) == .outOfText, "SELECT should take the caret out")
        expect(PickerFieldMode.caretChange(from: .search, to: .select, fieldFocused: false) == nil, "a search ended by leaving should leave the caret where focus went")
        expect(PickerFieldMode.caretChange(from: .search, to: .search, fieldFocused: true) == nil, "no mode change moves no caret")
    }

    @Test static func pathRowsDontFallBackToRecentsForATypedPath() {
        let recents = ["/r/one", "/r/two"]
        expect(SuggestionList.pathRows(suggestions: [], recents: recents, query: "/tmp/nope", recentsOnly: false, maxRows: 3) == ["/tmp/nope"], "a typed path with no suggestions should offer itself, not recents")
        expect(SuggestionList.pathRows(suggestions: [], recents: recents, query: "", recentsOnly: false, maxRows: 3) == recents, "an empty path should offer the recents")
        expect(SuggestionList.pathRows(suggestions: ["/a"], recents: recents, query: "/a", recentsOnly: true, maxRows: 3) == recents, "⌃r should offer the recents")
        expect(SuggestionList.pathRows(suggestions: ["/a", "/b", "/c", "/d"], recents: [], query: "/", recentsOnly: false, maxRows: 3) == ["/a", "/b", "/c"], "at most three rows")
    }

    @Test static func suggestionListRemembersAMovedHighlight() {
        var list = SuggestionList()
        list.show(["/a", "/b"])
        expect(!list.moved, "fresh rows have no moved highlight: Return keeps the typed path")
        list.moveHighlight(1)
        expect(list.moved && list.highlighted == "/b", "↓ should mark the highlight as chosen")
        list.show(["/c"])
        expect(!list.moved, "new rows should forget the move")
    }
}
