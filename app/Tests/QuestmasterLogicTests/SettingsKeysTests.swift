import Foundation
import QuestmasterCore
import Testing

/// The Settings key model (`SettingsKeys`), tested per page: the same keys mean the same thing on every page, and the page
/// keys that differ (K and J on a project, [ and ] on Models, r and n on Projects) are checked where they apply.
struct SettingsKeysTests {
    /// Every page the sidebar or Projects opens, with a project's page among them.
    private static let pages: [SettingsSection] = [.display, .agents, .projects, .project("repo-a"), .tmux, .daemon]

    private static func route(
        _ press: Keymap.KeyPress,
        on page: SettingsSection,
        editing: Bool = false,
        arranging: Bool = false
    ) -> SettingsKeyRoute {
        SettingsKeys.route(press, in: SettingsKeyState(page: page, editing: editing, arranging: arranging))
    }

    @Test static func everyPageMovesStopsWithJAndK() {
        for page in pages {
            expect(route(keyPress("j", keyCode: 38), on: page) == .command(.moveStop(1)), "j should move down on \(page)")
            expect(route(keyPress("k", keyCode: 40), on: page) == .command(.moveStop(-1)), "k should move up on \(page)")
            expect(route(keyPress("J", [.shift, .command], keyCode: 38), on: page) == .command(.moveStop(1)),
                   "⇧⌘J should move down on \(page)")
            expect(route(keyPress("K", [.shift, .command], keyCode: 40), on: page) == .command(.moveStop(-1)),
                   "⇧⌘K should move up on \(page)")
        }
    }

    @Test static func everyPageChangesValuesWithHLAndArrows() {
        for page in pages {
            expect(route(keyPress("h", keyCode: 4), on: page) == .command(.changeValue(-1)), "h should step a value back on \(page)")
            expect(route(keyPress("l", keyCode: 37), on: page) == .command(.changeValue(1)), "l should step a value forward on \(page)")
            expect(route(keyPress(nil, keyCode: 123), on: page) == .command(.changeValue(-1)), "← should step a value back on \(page)")
            expect(route(keyPress(nil, keyCode: 124), on: page) == .command(.changeValue(1)), "→ should step a value forward on \(page)")
            expect(route(keyPress("H", [.shift, .command], keyCode: 4), on: page) == .command(.changeValue(-1)),
                   "⇧⌘H should step a value back on \(page)")
            expect(route(keyPress("L", [.shift, .command], keyCode: 37), on: page) == .command(.changeValue(1)),
                   "⇧⌘L should step a value forward on \(page)")
        }
    }

    @Test static func everyPageReturnActs() {
        for page in pages {
            expect(route(keyPress("\r", keyCode: 36), on: page) == .command(.activate), "Return should act on \(page)")
            expect(route(keyPress("\r", keyCode: 76), on: page) == .command(.activate), "keypad Enter should act on \(page)")
            expect(route(keyPress("\r", [.command], keyCode: 36), on: page) == .command(.activate), "⌘Return should act on \(page)")
        }
    }

    @Test static func everyPageEscStepsBack() {
        for page in pages {
            expect(route(keyPress("\u{1B}", keyCode: 53), on: page) == .command(.back), "Esc should step back on \(page)")
            expect(route(keyPress("[", [.control], keyCode: 33), on: page) == .command(.back), "⌃[ should step back on \(page)")
        }
    }

    @Test static func spaceTakesNoActionOnAnyPage() {
        for page in pages {
            expect(route(keyPress(" ", keyCode: 49), on: page) == .consumed, "Space should take no action on \(page)")
        }
    }

    @Test static func tabAndControlJKTakeNothingOnAnyPage() {
        for page in pages {
            expect(route(keyPress("\t", keyCode: 48), on: page) == .consumed, "Tab should do nothing on \(page)")
            expect(route(keyPress("\t", [.shift], keyCode: 48), on: page) == .consumed, "⇧Tab should do nothing on \(page)")
            expect(route(keyPress("j", [.control], keyCode: 38), on: page) == .consumed, "⌃J should do nothing on \(page)")
            expect(route(keyPress("k", [.control], keyCode: 40), on: page) == .consumed, "⌃K should do nothing on \(page)")
        }
    }

    /// [ and ] switch the agent tabs on Models. On every other page they do nothing, so Tmux's keys never reach the hidden
    /// Models tab.
    @Test static func bracketsSwitchAgentTabsOnModelsOnly() {
        expect(route(keyPress("[", keyCode: 33), on: .agents) == .command(.agentTab(-1)), "[ should switch to the previous agent tab")
        expect(route(keyPress("]", keyCode: 30), on: .agents) == .command(.agentTab(1)), "] should switch to the next agent tab")
        for page in pages where page != .agents {
            expect(route(keyPress("[", keyCode: 33), on: page) == .consumed, "[ should do nothing on \(page)")
            expect(route(keyPress("]", keyCode: 30), on: page) == .consumed, "] should do nothing on \(page)")
        }
    }

    @Test static func kAndJStepTheSidebarOnEveryPage() {
        for page in pages {
            expect(route(keyPress("K", [.shift], keyCode: 40), on: page) == .command(.page(-1)), "K should step the sidebar back on \(page)")
            expect(route(keyPress("J", [.shift], keyCode: 38), on: page) == .command(.page(1)), "J should step the sidebar forward on \(page)")
        }
    }

    /// Letters start no search from the normal state: Return enters a field, and typing belongs to it only then.
    @Test static func letterKeysStartNoSearchInTheNormalState() {
        for page in pages {
            for letter in ["s", "e", "a", "q", "9"] {
                expect(route(keyPress(letter, keyCode: 0), on: page) == .consumed, "\(letter) should type nowhere in the normal state on \(page)")
            }
        }
    }

    /// Projects has no edit key: e takes nothing, and the project's page is reached by Return or a click.
    @Test static func eIsNoEditKeyOnProjects() {
        expect(route(keyPress("e", keyCode: 14), on: .projects) == .consumed, "e should take nothing on Projects")
    }

    @Test static func projectsArrangeAndAddOnlyFromTheNormalState() {
        expect(route(keyPress("r", keyCode: 15), on: .projects) == .command(.arrange), "r should start arranging on Projects")
        expect(route(keyPress("n", keyCode: 45), on: .projects) == .command(.add), "n should add a project on Projects")
        for page in pages where page != .projects {
            expect(route(keyPress("r", keyCode: 15), on: page) == .consumed, "r should do nothing on \(page)")
            expect(route(keyPress("n", keyCode: 45), on: page) == .consumed, "n should do nothing on \(page)")
        }
        expect(route(keyPress("r", keyCode: 15), on: .projects, arranging: true) == .consumed, "r should be taken while arranging")
        expect(route(keyPress("n", keyCode: 45), on: .projects, arranging: true) == .consumed, "n should be taken while arranging")
    }

    /// While arranging, K and J move the highlighted project, j and k move the highlight, Return saves and Esc cancels, and
    /// the sidebar keys are off.
    @Test static func arrangingHoldsItsKeys() {
        expect(route(keyPress("K", [.shift], keyCode: 40), on: .projects, arranging: true) == .command(.moveArrangedRow(-1)),
               "K should move the arranged project up")
        expect(route(keyPress("J", [.shift], keyCode: 38), on: .projects, arranging: true) == .command(.moveArrangedRow(1)),
               "J should move the arranged project down")
        expect(route(keyPress("j", keyCode: 38), on: .projects, arranging: true) == .command(.moveStop(1)),
               "j should move the highlight while arranging")
        expect(route(keyPress("\r", keyCode: 36), on: .projects, arranging: true) == .command(.activate), "Return should save the order")
        expect(route(keyPress("\u{1B}", keyCode: 53), on: .projects, arranging: true) == .command(.back), "Esc should cancel arranging")
        expect(route(keyPress(nil, keyCode: 126), on: .projects, arranging: true) == .consumed, "↑ should move nothing while arranging")
    }

    @Test static func editingTypesEveryLetter() {
        for page in pages {
            for character in ["h", "j", "k", "l", "e", "[", "]", " ", "J", "K", "s", "r"] {
                expect(route(keyPress(character, keyCode: 0), on: page, editing: true) == .typed,
                       "\(character) should type into the focused field on \(page)")
            }
        }
    }

    @Test static func editingReturnAndEscLeaveTheField() {
        for page in pages {
            expect(route(keyPress("\u{1B}", keyCode: 53), on: page, editing: true) == .command(.back), "Esc should leave the field on \(page)")
            expect(route(keyPress("\r", keyCode: 36), on: page, editing: true) == .command(.activate), "Return should end the field on \(page)")
            expect(route(keyPress("\r", [.command], keyCode: 36), on: page, editing: true) == .command(.activate),
                   "⌘Return should end the field on \(page)")
        }
    }

    @Test static func editingSwallowsTabAndControlJK() {
        for page in pages {
            expect(route(keyPress("\t", keyCode: 48), on: page, editing: true) == .consumed, "Tab should be swallowed in a field on \(page)")
            expect(route(keyPress("\t", [.shift], keyCode: 48), on: page, editing: true) == .consumed,
                   "⇧Tab should be swallowed in a field on \(page)")
            expect(route(keyPress("j", [.control], keyCode: 38), on: page, editing: true) == .consumed, "⌃J should be swallowed in a field on \(page)")
            expect(route(keyPress("k", [.control], keyCode: 40), on: page, editing: true) == .consumed, "⌃K should be swallowed in a field on \(page)")
        }
    }

    @Test static func editingArrowsMoveTheCaret() {
        for page in pages {
            expect(route(keyPress(nil, keyCode: 125), on: page, editing: true) == .typed, "↓ should move the caret on \(page)")
            expect(route(keyPress(nil, keyCode: 126), on: page, editing: true) == .typed, "↑ should move the caret on \(page)")
        }
    }

    /// A model or colour search keeps its own arrows, Return and Esc, and Tab takes nothing in it: Tab would be a second key out
    /// of the search, beside Return and Esc.
    @Test static func searchTakesNoTab() {
        expect(SettingsKeys.searchCommand(keyPress("\t", keyCode: 48), mode: .search, showsSuggestions: true) == nil,
               "Tab should take nothing in a search")
        expect(SettingsKeys.searchCommand(keyPress("\t", [.shift], keyCode: 48), mode: .search, showsSuggestions: true) == nil,
               "⇧Tab should take nothing in a search")
        expect(SettingsKeys.searchCommand(keyPress("\r", keyCode: 36), mode: .search, showsSuggestions: true) == .pick,
               "Return should pick the highlighted suggestion")
        expect(SettingsKeys.searchCommand(keyPress("\r", keyCode: 36), mode: .search, showsSuggestions: false) == .endSearch,
               "Return with no suggestion should end the search")
        expect(SettingsKeys.searchCommand(keyPress("\u{1B}", keyCode: 53), mode: .search, showsSuggestions: true) == .restore,
               "Esc should restore the value the search started from")
        expect(SettingsKeys.searchCommand(keyPress(nil, keyCode: 126), mode: .search, showsSuggestions: true) == .moveHighlight(-1),
               "↑ should move the suggestion highlight")
    }

    /// ⌘ keys belong to the menu, so a page neither takes nor types them.
    @Test static func commandKeysBelongToTheMenu() {
        for page in pages {
            expect(route(keyPress("w", [.command], keyCode: 13), on: page) == .passThrough, "⌘W should reach the menu on \(page)")
            expect(route(keyPress("k", [.command], keyCode: 40), on: page) == .passThrough, "⌘K should reach the menu on \(page)")
            expect(route(keyPress("w", [.command], keyCode: 13), on: page, editing: true) == .passThrough,
                   "⌘W should reach the menu while typing on \(page)")
        }
    }

    /// Esc leaves a project's page for Projects; the other pages have no parent, so Esc closes Settings from them.
    @Test static func escFromAProjectPageGoesBackToProjects() {
        expect(SettingsSection.project("repo-a").parentPage == .projects, "a project's page should go back to Projects")
        for page in pages where page.parentPage != nil {
            expect(page == .project("repo-a"), "only a project's page should have a parent, got \(page)")
        }
        expect(SettingsSection.projects.parentPage == nil, "Projects is a top-level page, so Esc closes Settings from it")
        expect(SettingsSection.agents.parentPage == nil, "Models is a top-level page")
    }

    @Test static func projectPageStopsOpenOnTheNameAndWrap() {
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
    @Test static func projectPageStopsKeepThePartWhereTheRowHasIt() {
        let open = ProjectPageStop.instructions(InstructionsStop(audience: .shared, part: .openEditor))
        expect(ProjectPageStop.delete.moved(by: -1, parts: { _ in [.field, .openEditor] }) == .instructions(InstructionsStop(audience: .shared)),
               "k from the Delete row lands on the field: only a move from the row itself keeps a part")
        expect(open.moved(by: 1, parts: { _ in [.field, .openEditor] }) == .delete, "j from a button should leave the row")
    }

    /// An instructions text field is multi-line: Return types a line break there, and only Esc (or ⌘Return) ends the typing. Every
    /// other typed text keeps Return as its end.
    @Test static func instructionsFieldsTakeReturnAsALineBreak() {
        for page in [SettingsSection.instructions, .project("repo-a")] {
            let state = SettingsKeyState(page: page, editing: true, multiline: true)
            expect(SettingsKeys.route(keyPress("\r", keyCode: 36), in: state) == .typed, "Return should type a line break in a multi-line field on \(page)")
            expect(SettingsKeys.route(keyPress("\u{1B}", keyCode: 53), in: state) == .command(.back), "Esc should end a multi-line field on \(page)")
            expect(SettingsKeys.route(keyPress("\r", [.command], keyCode: 36), in: state) == .command(.activate), "⌘Return should end a multi-line field on \(page)")
            expect(SettingsKeys.route(keyPress("a", keyCode: 0), in: state) == .typed, "letters should be typed in a multi-line field on \(page)")
            expect(SettingsKeys.route(keyPress("\t", keyCode: 48), in: state) == .consumed, "Tab should be swallowed in a multi-line field on \(page)")
        }
        let single = SettingsKeyState(page: .project("repo-a"), editing: true)
        expect(SettingsKeys.route(keyPress("\r", keyCode: 36), in: single) == .command(.activate), "Return should still end a single-line field")
    }

    /// ⌘S saves in any state, typing or not, and no other ⌘ chord is taken by it.
    @Test static func commandSSavesTheFocusedDocument() {
        for editing in [false, true] {
            let state = SettingsKeyState(page: .instructions, editing: editing, multiline: editing)
            expect(SettingsKeys.route(keyPress("s", [.command], keyCode: 1), in: state) == .command(.save), "⌘S should save (editing: \(editing))")
        }
        expect(SettingsKeys.route(keyPress("s", keyCode: 1), in: SettingsKeyState(page: .instructions)) == .passThrough
            || SettingsKeys.route(keyPress("s", keyCode: 1), in: SettingsKeyState(page: .instructions)) == .consumed,
               "a bare s should not save")
        expect(SettingsKeys.route(keyPress("k", [.command], keyCode: 40), in: SettingsKeyState(page: .instructions, editing: true, multiline: true)) == .passThrough,
               "⌘K should still reach the menu from a multi-line field")
    }
}
