import Foundation
import QuestmasterCore

struct InstructionsDraftsTests {
    static func run() {
        cleanStatesShowNoDots()
        aGeneralDraftMarksTheInstructionsTabOnly()
        aProjectDraftMarksTheProjectsTabAndItsRow()
        aConflictedDraftCountsAsADraft()
        anUntouchedDefaultIsNoDraft()
        theQuitListFollowsTheFixedOrderAndNamesEachSlot()
        theQuitMessageCountsAndAgrees()
        afterSaveAllQuitsWhenNothingIsLeft()
        afterSaveAllReopensTheFirstSlotThatFailed()
        onlyASavableDraftIsSent()
        theChipShowsPendingStateOverTheSlotsOwn()
        theFieldGrowsWithItsTextBetweenItsLimits()
        aProjectRowSaysWhatWaitsAndHowManySessions()
        theQuitSheetsFocusWrapsAndStartsOnSaveAll()
        quitAsksOnlyWhenADraftWaitsAndSomeoneCanAnswer()
        print("InstructionsDraftsTests: all tests passed")
    }

    private static let projects = [
        InstructionsProjectRef(id: "/p/alpha", name: "alpha"),
        InstructionsProjectRef(id: "/p/beta", name: "beta"),
    ]

    private static func slot(_ audience: InstructionsAudience, _ project: String? = nil) -> InstructionsSlot {
        InstructionsSlot(scope: project.map(InstructionsScope.project) ?? .general, audience: audience)
    }

    private static func loaded(_ text: String = "Saved.\n", isDefault: Bool = false) -> InstructionsEditorState {
        var state = InstructionsEditorState()
        state.beginLoad()
        state.finishLoad(.success(InstructionsContent(text: text, exists: !isDefault, isDefault: isDefault, rev: isDefault ? "" : "r1")))
        return state
    }

    private static func dirty(_ text: String = "Changed.\n") -> InstructionsEditorState {
        var state = loaded()
        state.edit(text)
        return state
    }

    private static func conflicted() -> InstructionsEditorState {
        var state = dirty()
        state.beginLoad()
        state.finishLoad(.success(InstructionsContent(text: "Elsewhere.\n", exists: true, isDefault: false, rev: "r2")))
        return state
    }

    private static func cleanStatesShowNoDots() {
        let states = [slot(.shared): loaded(), slot(.master): loaded(), slot(.shared, "/p/alpha"): loaded()]
        expect(!InstructionsDrafts.generalIsDirty(states), "clean general slots show no Instructions dot")
        expect(!InstructionsDrafts.projectsAreDirty(states), "clean project slots show no Projects dot")
        expect(InstructionsDrafts.dirtyProjectIDs(states).isEmpty, "no project row shows a dot")
        expect(InstructionsDrafts.dirtySlots(states, projects: projects).isEmpty, "nothing is listed for quitting")
        expect(InstructionsDrafts.dirtySlots([:], projects: projects).isEmpty, "no states, no drafts")
    }

    private static func aGeneralDraftMarksTheInstructionsTabOnly() {
        let states = [slot(.master): dirty(), slot(.shared, "/p/alpha"): loaded()]
        expect(InstructionsDrafts.generalIsDirty(states), "a general draft marks the Instructions tab")
        expect(!InstructionsDrafts.projectsAreDirty(states), "a general draft does not mark the Projects tab")
    }

    private static func aProjectDraftMarksTheProjectsTabAndItsRow() {
        let states = [slot(.master): loaded(), slot(.shared, "/p/beta"): dirty()]
        expect(!InstructionsDrafts.generalIsDirty(states), "a project draft does not mark the Instructions tab")
        expect(InstructionsDrafts.projectsAreDirty(states), "a project draft marks the Projects tab")
        expect(InstructionsDrafts.dirtyProjectIDs(states) == ["/p/beta"], "only the drafted project's row shows a dot")
    }

    private static func aConflictedDraftCountsAsADraft() {
        let states = [slot(.worker): conflicted()]
        expect(InstructionsDrafts.generalIsDirty(states), "a conflicted draft still waits, so it is marked")
        expect(InstructionsDrafts.dirtySlots(states, projects: projects).count == 1, "a conflicted draft is listed for quitting")
    }

    private static func anUntouchedDefaultIsNoDraft() {
        var state = loaded("Built-in.\n", isDefault: true)
        state.edit("Built-in.\n")
        expect(!InstructionsDrafts.generalIsDirty([slot(.master): state]), "an untouched default is no draft")
    }

    private static func theQuitListFollowsTheFixedOrderAndNamesEachSlot() {
        let states = [
            slot(.shared, "/p/beta"): dirty(),
            slot(.worker): dirty(),
            slot(.shared, "/p/alpha"): dirty(),
            slot(.master): dirty(),
            slot(.shared, "/p/gone"): dirty(),
        ]
        let labels = InstructionsDrafts.dirtySlots(states, projects: projects).map(\.label)
        expect(labels == [
            "General · Master",
            "General · Worker",
            "alpha · Shared instructions",
            "beta · Shared instructions",
            "/p/gone · Shared instructions",
        ], "general slots first, then listed projects in order, then unlisted ones; got \(labels)")
    }

    private static func theQuitMessageCountsAndAgrees() {
        expect(InstructionsDrafts.quitMessage(count: 2) == "2 instructions have unsaved changes. Quitting loses them.", "the plural message")
        expect(InstructionsDrafts.quitMessage(count: 1) == "1 instruction has unsaved changes. Quitting loses it.", "the singular message")
        expect(InstructionsDrafts.quitTitle == "Unsaved instructions", "the sheet's title")
    }

    private static func afterSaveAllQuitsWhenNothingIsLeft() {
        let states = [slot(.master): loaded(), slot(.shared, "/p/alpha"): loaded()]
        expect(InstructionsDrafts.afterSaveAll(states, projects: projects) == .terminate, "every draft saved, so quit")
    }

    private static func afterSaveAllReopensTheFirstSlotThatFailed() {
        let states = [
            slot(.master): loaded(),
            slot(.worker): conflicted(),
            slot(.shared, "/p/alpha"): dirty(),
        ]
        guard case .reopen(let failed) = InstructionsDrafts.afterSaveAll(states, projects: projects) else {
            fail("a draft left unsaved should cancel the quit")
        }
        expect(failed.slot == slot(.worker) && failed.label == "General · Worker", "the first failed slot in the fixed order, got \(failed)")
        var tooLarge = loaded()
        tooLarge.edit(String(repeating: "x", count: InstructionsEditorState.defaultLimitBytes + 1))
        guard case .reopen(let project) = InstructionsDrafts.afterSaveAll([slot(.shared, "/p/beta"): tooLarge], projects: projects) else {
            fail("a too large draft should cancel the quit")
        }
        expect(project.slot == slot(.shared, "/p/beta"), "a project's failed slot is where Settings opens")
    }

    private static func onlyASavableDraftIsSent() {
        expect(InstructionsDrafts.savable(dirty()), "a plain draft is sent")
        expect(!InstructionsDrafts.savable(conflicted()), "a conflicted draft is left for the user")
        var tooLarge = loaded()
        tooLarge.edit(String(repeating: "x", count: InstructionsEditorState.defaultLimitBytes + 1))
        expect(!InstructionsDrafts.savable(tooLarge), "an over-limit draft is left for the user")
        expect(!InstructionsDrafts.savable(loaded()), "a clean slot has nothing to send")
    }

    private static func theChipShowsPendingStateOverTheSlotsOwn() {
        let row = InstructionsSlotRow(audience: .master, scope: .general, hasFile: true)
        expect(InstructionsSlotChip(row: row, editor: loaded()) == InstructionsSlotChip(text: "custom", tone: .body), "a saved slot is custom, in body text")
        expect(InstructionsSlotChip(row: row, editor: dirty()) == InstructionsSlotChip(text: "unsaved", tone: .unsaved), "a draft is unsaved, in the accent")
        expect(InstructionsSlotChip(row: row, editor: conflicted()) == InstructionsSlotChip(text: "conflict", tone: .conflict), "a conflict outranks unsaved")
        let empty = InstructionsSlotRow(audience: .shared, scope: .general, hasFile: false)
        expect(InstructionsSlotChip(row: empty, editor: InstructionsEditorState()) == InstructionsSlotChip(text: "empty", tone: .meta), "an empty slot is in meta text")
        let builtIn = InstructionsSlotRow(audience: .worker, scope: .general, hasFile: false)
        expect(InstructionsSlotChip(row: builtIn, editor: InstructionsEditorState()).text == "default", "a built-in slot is default")
        let project = InstructionsSlotRow(audience: .shared, scope: .project("/p/alpha"), hasFile: true)
        expect(InstructionsSlotChip(row: project, editor: loaded()).text == "set", "a project's saved slot is set")
    }

    private static func theFieldGrowsWithItsTextBetweenItsLimits() {
        expect(InstructionsFieldHeight.height(contentHeight: 0) == 200, "an empty field is 200 tall")
        expect(InstructionsFieldHeight.height(contentHeight: 280) == 280, "a field grows with its text")
        expect(InstructionsFieldHeight.height(contentHeight: 900) == 400, "a field stops at 400 and scrolls")
    }

    private static func aProjectRowSaysWhatWaitsAndHowManySessions() {
        expect(ProjectRowMeta.text(sessionCount: 6, hasInstructions: true, hasDraft: false) == "6 sessions \u{00B7} instructions", "sessions, then instructions")
        expect(ProjectRowMeta.text(sessionCount: 1, hasInstructions: true, hasDraft: true) == "unsaved instructions \u{00B7} 1 session", "a draft leads and replaces the instructions mark")
        expect(ProjectRowMeta.text(sessionCount: 0, hasInstructions: false, hasDraft: false) == "\u{2014}", "nothing to say is a dash")
        expect(ProjectRowMeta.text(sessionCount: 0, hasInstructions: true, hasDraft: true) == "unsaved instructions", "a draft alone")
    }

    private static func theQuitSheetsFocusWrapsAndStartsOnSaveAll() {
        expect(QuitPromptButton.initial == .saveAll, "Save all starts focused")
        expect(QuitPromptButton.saveAll.moved(by: 1) == .cancel, "forward wraps to Cancel")
        expect(QuitPromptButton.cancel.moved(by: -1) == .saveAll, "back wraps to Save all")
        expect(QuitPromptButton.cancel.moved(by: 1) == .discard && QuitPromptButton.discard.moved(by: 1) == .saveAll, "forward goes Cancel, Discard, Save all")
        expect(QuitPromptButton.allCases.map(\.title) == ["Cancel", "Discard", "Save all"], "the buttons' labels")
    }

    private static func quitAsksOnlyWhenADraftWaitsAndSomeoneCanAnswer() {
        expect(QuitGate.decide(hasDrafts: true, fromSignal: false, windowCanShow: true) == .ask, "a draft and a window ask")
        expect(QuitGate.decide(hasDrafts: false, fromSignal: false, windowCanShow: true) == .proceed, "no draft goes ahead")
        expect(QuitGate.decide(hasDrafts: true, fromSignal: true, windowCanShow: true) == .proceed, "a signal goes ahead")
        expect(QuitGate.decide(hasDrafts: true, fromSignal: false, windowCanShow: false) == .proceed, "no window to ask in goes ahead")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("InstructionsDraftsTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
