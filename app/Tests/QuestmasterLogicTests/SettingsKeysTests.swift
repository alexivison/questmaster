import Foundation
import QuestmasterCore

/// The Settings key model (`SettingsKeys`), tested per page: the same keys mean the same thing on every page, and the page
/// keys that differ (K and J on a project, [ and ] on Models, r and n on Projects) are checked where they apply.
struct SettingsKeysTests {
    static func run() {
        everyPageMovesStopsWithJAndK()
        everyPageChangesValuesWithHLAndArrows()
        everyPageReturnActs()
        everyPageEscStepsBack()
        spaceTakesNoActionOnAnyPage()
        tabAndControlJKTakeNothingOnAnyPage()
        bracketsSwitchAgentTabsOnModelsOnly()
        kAndJStepTheSidebarOnEveryPage()
        letterKeysStartNoSearchInTheNormalState()
        eIsNoEditKeyOnProjects()
        projectsArrangeAndAddOnlyFromTheNormalState()
        arrangingHoldsItsKeys()
        editingTypesEveryLetter()
        editingReturnAndEscLeaveTheField()
        editingSwallowsTabAndControlJK()
        editingArrowsMoveTheCaret()
        searchTakesNoTab()
        commandKeysBelongToTheMenu()
        escFromAProjectPageGoesBackToProjects()
        projectPageStopsOpenOnTheNameAndWrap()
        projectPageStopsKeepThePartWhereTheRowHasIt()
        instructionsFieldsTakeReturnAsALineBreak()
        commandSSavesTheFocusedDocument()
        print("SettingsKeysTests: all tests passed")
    }

    /// Every page the sidebar or Projects opens, with a project's page among them.
    private static let pages: [SettingsSection] = [.display, .modelsAndReasoning, .projects, .project("repo-a"), .tmux]

    private static func press(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static func route(
        _ press: Keymap.KeyPress,
        on page: SettingsSection,
        editing: Bool = false,
        arranging: Bool = false
    ) -> SettingsKeyRoute {
        SettingsKeys.route(press, in: SettingsKeyState(page: page, editing: editing, arranging: arranging))
    }

    private static func everyPageMovesStopsWithJAndK() {
        for page in pages {
            expect(route(press("j", keyCode: 38), on: page) == .command(.moveStop(1)), "j should move down on \(page)")
            expect(route(press("k", keyCode: 40), on: page) == .command(.moveStop(-1)), "k should move up on \(page)")
            expect(route(press("J", [.shift, .command], keyCode: 38), on: page) == .command(.moveStop(1)),
                   "⇧⌘J should move down on \(page)")
            expect(route(press("K", [.shift, .command], keyCode: 40), on: page) == .command(.moveStop(-1)),
                   "⇧⌘K should move up on \(page)")
        }
    }

    private static func everyPageChangesValuesWithHLAndArrows() {
        for page in pages {
            expect(route(press("h", keyCode: 4), on: page) == .command(.changeValue(-1)), "h should step a value back on \(page)")
            expect(route(press("l", keyCode: 37), on: page) == .command(.changeValue(1)), "l should step a value forward on \(page)")
            expect(route(press(nil, keyCode: 123), on: page) == .command(.changeValue(-1)), "← should step a value back on \(page)")
            expect(route(press(nil, keyCode: 124), on: page) == .command(.changeValue(1)), "→ should step a value forward on \(page)")
            expect(route(press("H", [.shift, .command], keyCode: 4), on: page) == .command(.changeValue(-1)),
                   "⇧⌘H should step a value back on \(page)")
            expect(route(press("L", [.shift, .command], keyCode: 37), on: page) == .command(.changeValue(1)),
                   "⇧⌘L should step a value forward on \(page)")
        }
    }

    private static func everyPageReturnActs() {
        for page in pages {
            expect(route(press("\r", keyCode: 36), on: page) == .command(.activate), "Return should act on \(page)")
            expect(route(press("\r", keyCode: 76), on: page) == .command(.activate), "keypad Enter should act on \(page)")
            expect(route(press("\r", [.command], keyCode: 36), on: page) == .command(.activate), "⌘Return should act on \(page)")
        }
    }

    private static func everyPageEscStepsBack() {
        for page in pages {
            expect(route(press("\u{1B}", keyCode: 53), on: page) == .command(.back), "Esc should step back on \(page)")
            expect(route(press("[", [.control], keyCode: 33), on: page) == .command(.back), "⌃[ should step back on \(page)")
        }
    }

    private static func spaceTakesNoActionOnAnyPage() {
        for page in pages {
            expect(route(press(" ", keyCode: 49), on: page) == .consumed, "Space should take no action on \(page)")
        }
    }

    private static func tabAndControlJKTakeNothingOnAnyPage() {
        for page in pages {
            expect(route(press("\t", keyCode: 48), on: page) == .consumed, "Tab should do nothing on \(page)")
            expect(route(press("\t", [.shift], keyCode: 48), on: page) == .consumed, "⇧Tab should do nothing on \(page)")
            expect(route(press("j", [.control], keyCode: 38), on: page) == .consumed, "⌃J should do nothing on \(page)")
            expect(route(press("k", [.control], keyCode: 40), on: page) == .consumed, "⌃K should do nothing on \(page)")
        }
    }

    /// [ and ] switch the agent tabs on Models. On every other page they do nothing, so Tmux's keys never reach the hidden
    /// Models tab.
    private static func bracketsSwitchAgentTabsOnModelsOnly() {
        expect(route(press("[", keyCode: 33), on: .modelsAndReasoning) == .command(.agentTab(-1)), "[ should switch to the previous agent tab")
        expect(route(press("]", keyCode: 30), on: .modelsAndReasoning) == .command(.agentTab(1)), "] should switch to the next agent tab")
        for page in pages where page != .modelsAndReasoning {
            expect(route(press("[", keyCode: 33), on: page) == .consumed, "[ should do nothing on \(page)")
            expect(route(press("]", keyCode: 30), on: page) == .consumed, "] should do nothing on \(page)")
        }
    }

    private static func kAndJStepTheSidebarOnEveryPage() {
        for page in pages {
            expect(route(press("K", [.shift], keyCode: 40), on: page) == .command(.page(-1)), "K should step the sidebar back on \(page)")
            expect(route(press("J", [.shift], keyCode: 38), on: page) == .command(.page(1)), "J should step the sidebar forward on \(page)")
        }
    }

    /// Letters start no search from the normal state: Return enters a field, and typing belongs to it only then.
    private static func letterKeysStartNoSearchInTheNormalState() {
        for page in pages {
            for letter in ["s", "e", "a", "q", "9"] {
                expect(route(press(letter, keyCode: 0), on: page) == .consumed, "\(letter) should type nowhere in the normal state on \(page)")
            }
        }
    }

    /// Projects has no edit key: e takes nothing, and the project's page is reached by Return or a click.
    private static func eIsNoEditKeyOnProjects() {
        expect(route(press("e", keyCode: 14), on: .projects) == .consumed, "e should take nothing on Projects")
    }

    private static func projectsArrangeAndAddOnlyFromTheNormalState() {
        expect(route(press("r", keyCode: 15), on: .projects) == .command(.arrange), "r should start arranging on Projects")
        expect(route(press("n", keyCode: 45), on: .projects) == .command(.add), "n should add a project on Projects")
        for page in pages where page != .projects {
            expect(route(press("r", keyCode: 15), on: page) == .consumed, "r should do nothing on \(page)")
            expect(route(press("n", keyCode: 45), on: page) == .consumed, "n should do nothing on \(page)")
        }
        expect(route(press("r", keyCode: 15), on: .projects, arranging: true) == .consumed, "r should be taken while arranging")
        expect(route(press("n", keyCode: 45), on: .projects, arranging: true) == .consumed, "n should be taken while arranging")
    }

    /// While arranging, K and J move the highlighted project, j and k move the highlight, Return saves and Esc cancels, and
    /// the sidebar keys are off.
    private static func arrangingHoldsItsKeys() {
        expect(route(press("K", [.shift], keyCode: 40), on: .projects, arranging: true) == .command(.moveArrangedRow(-1)),
               "K should move the arranged project up")
        expect(route(press("J", [.shift], keyCode: 38), on: .projects, arranging: true) == .command(.moveArrangedRow(1)),
               "J should move the arranged project down")
        expect(route(press("j", keyCode: 38), on: .projects, arranging: true) == .command(.moveStop(1)),
               "j should move the highlight while arranging")
        expect(route(press("\r", keyCode: 36), on: .projects, arranging: true) == .command(.activate), "Return should save the order")
        expect(route(press("\u{1B}", keyCode: 53), on: .projects, arranging: true) == .command(.back), "Esc should cancel arranging")
        expect(route(press(nil, keyCode: 126), on: .projects, arranging: true) == .consumed, "↑ should move nothing while arranging")
    }

    private static func editingTypesEveryLetter() {
        for page in pages {
            for character in ["h", "j", "k", "l", "e", "[", "]", " ", "J", "K", "s", "r"] {
                expect(route(press(character, keyCode: 0), on: page, editing: true) == .typed,
                       "\(character) should type into the focused field on \(page)")
            }
        }
    }

    private static func editingReturnAndEscLeaveTheField() {
        for page in pages {
            expect(route(press("\u{1B}", keyCode: 53), on: page, editing: true) == .command(.back), "Esc should leave the field on \(page)")
            expect(route(press("\r", keyCode: 36), on: page, editing: true) == .command(.activate), "Return should end the field on \(page)")
            expect(route(press("\r", [.command], keyCode: 36), on: page, editing: true) == .command(.activate),
                   "⌘Return should end the field on \(page)")
        }
    }

    private static func editingSwallowsTabAndControlJK() {
        for page in pages {
            expect(route(press("\t", keyCode: 48), on: page, editing: true) == .consumed, "Tab should be swallowed in a field on \(page)")
            expect(route(press("\t", [.shift], keyCode: 48), on: page, editing: true) == .consumed,
                   "⇧Tab should be swallowed in a field on \(page)")
            expect(route(press("j", [.control], keyCode: 38), on: page, editing: true) == .consumed, "⌃J should be swallowed in a field on \(page)")
            expect(route(press("k", [.control], keyCode: 40), on: page, editing: true) == .consumed, "⌃K should be swallowed in a field on \(page)")
        }
    }

    private static func editingArrowsMoveTheCaret() {
        for page in pages {
            expect(route(press(nil, keyCode: 125), on: page, editing: true) == .typed, "↓ should move the caret on \(page)")
            expect(route(press(nil, keyCode: 126), on: page, editing: true) == .typed, "↑ should move the caret on \(page)")
        }
    }

    /// A model or colour search keeps its own arrows, Return and Esc, and Tab takes nothing in it: Tab would be a second key out
    /// of the search, beside Return and Esc.
    private static func searchTakesNoTab() {
        expect(SettingsKeys.searchCommand(press("\t", keyCode: 48), mode: .search, showsSuggestions: true) == nil,
               "Tab should take nothing in a search")
        expect(SettingsKeys.searchCommand(press("\t", [.shift], keyCode: 48), mode: .search, showsSuggestions: true) == nil,
               "⇧Tab should take nothing in a search")
        expect(SettingsKeys.searchCommand(press("\r", keyCode: 36), mode: .search, showsSuggestions: true) == .pick,
               "Return should pick the highlighted suggestion")
        expect(SettingsKeys.searchCommand(press("\r", keyCode: 36), mode: .search, showsSuggestions: false) == .endSearch,
               "Return with no suggestion should end the search")
        expect(SettingsKeys.searchCommand(press("\u{1B}", keyCode: 53), mode: .search, showsSuggestions: true) == .restore,
               "Esc should restore the value the search started from")
        expect(SettingsKeys.searchCommand(press(nil, keyCode: 126), mode: .search, showsSuggestions: true) == .moveHighlight(-1),
               "↑ should move the suggestion highlight")
    }

    /// ⌘ keys belong to the menu, so a page neither takes nor types them.
    private static func commandKeysBelongToTheMenu() {
        for page in pages {
            expect(route(press("w", [.command], keyCode: 13), on: page) == .passThrough, "⌘W should reach the menu on \(page)")
            expect(route(press("k", [.command], keyCode: 40), on: page) == .passThrough, "⌘K should reach the menu on \(page)")
            expect(route(press("w", [.command], keyCode: 13), on: page, editing: true) == .passThrough,
                   "⌘W should reach the menu while typing on \(page)")
        }
    }

    /// Esc leaves a project's page for Projects; the other pages have no parent, so Esc closes Settings from them.
    private static func escFromAProjectPageGoesBackToProjects() {
        expect(SettingsSection.project("repo-a").parentPage == .projects, "a project's page should go back to Projects")
        for page in pages where page.parentPage != nil {
            expect(page == .project("repo-a"), "only a project's page should have a parent, got \(page)")
        }
        expect(SettingsSection.projects.parentPage == nil, "Projects is a top-level page, so Esc closes Settings from it")
        expect(SettingsSection.modelsAndReasoning.parentPage == nil, "Models is a top-level page")
    }

    private static func projectPageStopsOpenOnTheNameAndWrap() {
        let parts: (InstructionsAudience) -> [InstructionsPart] = { _ in [.field, .openEditor] }
        let shared = ProjectPageStop.instructions(InstructionsStop(audience: .shared))
        expect(ProjectPageStop.first == .name, "a project's page should open on its name")
        expect(ProjectPageStop.name.moved(by: 1, parts: parts) == .color, "j from the name should reach the colour")
        expect(ProjectPageStop.color.moved(by: 1, parts: parts) == shared, "j from the colour should reach the Shared instructions field")
        expect(shared.moved(by: 1, parts: parts) == .delete, "j from Shared instructions should reach the Delete row")
        expect(ProjectPageStop.delete.moved(by: 1, parts: parts) == .name, "j from the Delete row should wrap to the name")
        expect(ProjectPageStop.name.moved(by: -1, parts: parts) == .delete, "k from the name should wrap to the Delete row")
        expect(ProjectPageStop.delete.moved(by: -1, parts: parts) == shared, "k from the Delete row should reach Shared instructions")
        expect(shared.moved(by: -1, parts: parts) == .color, "k from Shared instructions should reach the colour")
        expect(ProjectPageStop.color.moved(by: -1, parts: parts) == .name, "k from the colour should reach the name")
    }

    /// j and k into the instructions row keep the button the keys were on, else land on its field.
    private static func projectPageStopsKeepThePartWhereTheRowHasIt() {
        let open = ProjectPageStop.instructions(InstructionsStop(audience: .shared, part: .openEditor))
        expect(ProjectPageStop.delete.moved(by: -1, parts: { _ in [.field, .openEditor] }) == .instructions(InstructionsStop(audience: .shared)),
               "k from the Delete row lands on the field: only a move from the row itself keeps a part")
        expect(open.moved(by: 1, parts: { _ in [.field, .openEditor] }) == .delete, "j from a button should leave the row")
    }

    /// An instructions text field is multi-line: Return types a line break there, and only Esc (or ⌘Return) ends the typing. Every
    /// other typed text keeps Return as its end.
    private static func instructionsFieldsTakeReturnAsALineBreak() {
        for page in [SettingsSection.instructions, .project("repo-a")] {
            let state = SettingsKeyState(page: page, editing: true, multiline: true)
            expect(SettingsKeys.route(press("\r", keyCode: 36), in: state) == .typed, "Return should type a line break in a multi-line field on \(page)")
            expect(SettingsKeys.route(press("\u{1B}", keyCode: 53), in: state) == .command(.back), "Esc should end a multi-line field on \(page)")
            expect(SettingsKeys.route(press("\r", [.command], keyCode: 36), in: state) == .command(.activate), "⌘Return should end a multi-line field on \(page)")
            expect(SettingsKeys.route(press("a", keyCode: 0), in: state) == .typed, "letters should be typed in a multi-line field on \(page)")
            expect(SettingsKeys.route(press("\t", keyCode: 48), in: state) == .consumed, "Tab should be swallowed in a multi-line field on \(page)")
        }
        let single = SettingsKeyState(page: .project("repo-a"), editing: true)
        expect(SettingsKeys.route(press("\r", keyCode: 36), in: single) == .command(.activate), "Return should still end a single-line field")
    }

    /// ⌘S saves in any state, typing or not, and no other ⌘ chord is taken by it.
    private static func commandSSavesTheFocusedDocument() {
        for editing in [false, true] {
            let state = SettingsKeyState(page: .instructions, editing: editing, multiline: editing)
            expect(SettingsKeys.route(press("s", [.command], keyCode: 1), in: state) == .command(.save), "⌘S should save (editing: \(editing))")
        }
        expect(SettingsKeys.route(press("s", keyCode: 1), in: SettingsKeyState(page: .instructions)) == .passThrough
            || SettingsKeys.route(press("s", keyCode: 1), in: SettingsKeyState(page: .instructions)) == .consumed,
               "a bare s should not save")
        expect(SettingsKeys.route(press("k", [.command], keyCode: 40), in: SettingsKeyState(page: .instructions, editing: true, multiline: true)) == .passThrough,
               "⌘K should still reach the menu from a multi-line field")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("SettingsKeysTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
