import Foundation
import QuestmasterCore

struct TrackerCommandStateTests {
    static func run() {
        selectionMovementRecoversFromMissingSelection()
        selectionJumpsToTheEdges()
        selectedSessionUsesRenderedSelection()
        activeSessionBelongsToEachStore()
        staleSelectionRecoversToPreviousActiveRowAfterDelete()
        deletePlanSwitchesBeforeDeletingAttachedMaster()
        deletePlanClearsTerminalWhenNoRecoveryExists()
        deleteCommandEmitsConfirmationEffect()
        deletingAWorkerSwitchesToItsMasterWhenAttached()
        deletePlanSeesAnAttachedWorkerOfTheDeletedMaster()
        deleteRecoveryNeverLandsOnAWorker()
        activationCommandEmitsTypedEffects()
        beginRecolorSelectsTargetAndReportsStatus()
        recolorCommandsEmitStatusAndMutationEffects()
        inlineRecolorPreviewsConfirmsAndCancels()
        print("TrackerCommandStateTests: all tests passed")
    }

    private static func selectionMovementRecoversFromMissingSelection() {
        let rows = [
            trackerSession(id: "one"),
            trackerSession(id: "two"),
            trackerSession(id: "three"),
        ]
        var state = TrackerCommandState(selectedID: "missing")

        expect(state.renderedSelectedID(in: rows, currentTerminalSessionID: "two") == "two", "missing selection should recover to current row")
        expect(state.moveSelection(delta: 1, rows: rows, currentTerminalSessionID: "two"), "move from recovered selection should succeed")
        expect(state.selectedID == "three", "move down from current row should select three")
        expect(state.moveSelection(delta: 1, rows: rows, currentTerminalSessionID: "two"), "wrapped move should succeed")
        expect(state.selectedID == "one", "move down from last row should wrap to one")
    }

    /// gg and G select the first and last row, and an empty list has no edge to select.
    private static func selectionJumpsToTheEdges() {
        let rows = [
            trackerSession(id: "one"),
            trackerSession(id: "two"),
            trackerSession(id: "three"),
        ]
        var state = TrackerCommandState(selectedID: "two")

        expect(state.moveSelectionToEdge(last: true, rows: rows), "G should select the last row")
        expect(state.selectedID == "three", "G should select three, got \(String(describing: state.selectedID))")
        expect(state.moveSelectionToEdge(last: false, rows: rows), "gg should select the first row")
        expect(state.selectedID == "one", "gg should select one, got \(String(describing: state.selectedID))")
        expect(!state.moveSelectionToEdge(last: true, rows: []), "an empty list has no last row")
    }

    private static func selectedSessionUsesRenderedSelection() {
        let rows = [
            trackerSession(id: "qm-one"),
            trackerSession(id: "qm-current"),
        ]
        let state = TrackerCommandState(selectedID: "missing")

        expect(state.selectedSession(in: rows, currentTerminalSessionID: "qm-current")?.id == "qm-current", "selected session should recover to current row")
    }

    private static func activeSessionBelongsToEachStore() {
        let rows = [trackerSession(id: "qm-a"), trackerSession(id: "qm-b")]
        let first = RuntimeStore(sourceLabel: "first", currentTerminalSessionID: "qm-a")
        let second = RuntimeStore(sourceLabel: "second", currentTerminalSessionID: "qm-b")
        var firstState = TrackerCommandState()
        var secondState = TrackerCommandState()

        expect(firstState.renderedSelectedID(in: rows, currentTerminalSessionID: first.currentTerminalSessionID) == "qm-a", "first store should select its own terminal")
        expect(secondState.renderedSelectedID(in: rows, currentTerminalSessionID: second.currentTerminalSessionID) == "qm-b", "second store should select its own terminal")
        expect(firstState.effects(for: .activate(openedID: "qm-a"), rows: rows, currentTerminalSessionID: first.currentTerminalSessionID) == [.focusCurrentTerminal], "first store should focus its terminal")
        expect(secondState.effects(for: .activate(openedID: "qm-a"), rows: rows, currentTerminalSessionID: second.currentTerminalSessionID) == [.switchSession("qm-a")], "second store should switch to the other terminal")
    }

    private static func staleSelectionRecoversToPreviousActiveRowAfterDelete() {
        let previousRows = [
            trackerSession(id: "qm-previous"),
            trackerSession(id: "qm-deleted"),
            trackerSession(id: "qm-next"),
        ]
        let nextRows = [
            trackerSession(id: "qm-previous"),
            trackerSession(id: "qm-next"),
        ]
        var state = TrackerCommandState(selectedID: "qm-deleted")

        state.recoverStaleSelection(previousRows: previousRows, rows: nextRows, currentTerminalSessionID: nil)

        expect(state.selectedID == "qm-previous", "stale deleted selection recovered to \(String(describing: state.selectedID))")
    }

    private static func deletePlanSwitchesBeforeDeletingAttachedMaster() {
        let rows = [
            trackerSession(id: "qm-master", role: "master"),
            trackerSession(id: "qm-worker", role: "worker", parentID: "qm-master"),
            trackerSession(id: "qm-next"),
        ]
        guard let plan = TrackerCommandState.deletePlan(sessionID: "qm-master", sessions: rows, currentTerminalSessionID: "qm-worker") else {
            fail("delete plan was nil")
        }
        expect(plan.sessionID == "qm-master", "delete plan used \(plan.sessionID)")
        expect(plan.mutation.switchToSessionID == "qm-next", "delete should recover to next unaffected session")
        expect(plan.mutation.switchBeforeMutation, "delete should switch before deleting the attached master")
        expect(plan.mutation.switchBeforeMutationIntent == .switchSession, "active recovery should switch")
        expect(!plan.mutation.clearTerminalOnSuccess, "recovery delete should not clear terminal")
        assertRequest(plan.mutation.request, method: "delete", data: ["session_id": "qm-master"])
    }

    private static func deletePlanClearsTerminalWhenNoRecoveryExists() {
        let rows = [
            trackerSession(id: "qm-master", role: "master"),
            trackerSession(id: "qm-worker", role: "worker", parentID: "qm-master"),
        ]
        guard let plan = TrackerCommandState.deletePlan(sessionID: "qm-master", sessions: rows, currentTerminalSessionID: "qm-worker") else {
            fail("delete plan was nil")
        }
        expect(plan.mutation.switchToSessionID == nil, "delete should have no recovery session")
        expect(!plan.mutation.switchBeforeMutation, "delete without recovery should not switch first")
        expect(plan.mutation.clearTerminalOnSuccess, "delete of attached session without recovery should clear terminal")
        assertRequest(plan.mutation.request, method: "delete", data: ["session_id": "qm-master"])
    }

    private static func deleteCommandEmitsConfirmationEffect() {
        let rows = [
            trackerSession(id: "qm-master", role: "master"),
            trackerSession(id: "qm-worker", role: "worker", parentID: "qm-master"),
            trackerSession(id: "qm-next"),
        ]
        var state = TrackerCommandState()

        guard let effects = state.effects(
            for: .delete(sessionID: "qm-master"),
            rows: rows,
            currentTerminalSessionID: "qm-worker"
        ) else {
            fail("delete command produced no effects")
        }
        guard case .confirmDeleteThenMutation(let plan) = onlyEffect(effects) else {
            fail("delete command did not request confirmation: \(effects)")
        }
        expect(plan.sessionID == "qm-master", "delete confirmation used \(plan.sessionID)")
        expect(plan.mutation.switchBeforeMutation, "delete effect should keep switch-before-mutation plan")
        expect(plan.mutation.switchToSessionID == "qm-next", "delete effect should recover to next session")
    }

    /// A worker deleted from its Worker Log tab, while attached: the terminal goes to the nearest active session, here its master.
    private static func deletingAWorkerSwitchesToItsMasterWhenAttached() {
        let rows = [
            trackerSession(id: "qm-master", role: "master"),
            trackerSession(id: "qm-worker", role: "worker", parentID: "qm-master"),
            trackerSession(id: "qm-next"),
        ]
        guard let plan = TrackerCommandState.deletePlan(sessionID: "qm-worker", sessions: rows, currentTerminalSessionID: "qm-worker") else {
            fail("a worker has a delete plan")
        }
        expect(plan.sessionID == "qm-worker", "the plan deletes the worker, not its master")
        expect(plan.mutation.switchToSessionID == "qm-master" && plan.mutation.switchBeforeMutation, "deleting the attached worker switches to its master first")
        assertRequest(plan.mutation.request, method: "delete", data: ["session_id": "qm-worker"])
        let elsewhere = TrackerCommandState.deletePlan(sessionID: "qm-worker", sessions: rows, currentTerminalSessionID: "qm-master")
        expect(elsewhere?.mutation.switchToSessionID == nil && elsewhere?.mutation.clearTerminalOnSuccess == false, "deleting a worker leaves another attached session alone")
        expect(TrackerCommandState.deletePlan(sessionID: "gone", sessions: rows, currentTerminalSessionID: nil) == nil, "an unknown session has no plan")
    }

    /// The tracker has no row for a worker, so a plan over its selectable rows cannot see an attached worker of the master being
    /// deleted: it would leave the terminal on a session that is about to go. Over every session it switches away first.
    private static func deletePlanSeesAnAttachedWorkerOfTheDeletedMaster() {
        let all = [
            trackerSession(id: "qm-master", role: "master"),
            trackerSession(id: "qm-worker", role: "worker", parentID: "qm-master"),
            trackerSession(id: "qm-next"),
        ]
        let selectable = TrackerSessionShortcuts.selectableSessions(all)
        expect(selectable.map(\.id) == ["qm-master", "qm-next"], "the worker is not a selectable row")
        let blind = TrackerCommandState.deletePlan(sessionID: "qm-master", sessions: selectable, currentTerminalSessionID: "qm-worker")
        expect(blind?.mutation.switchToSessionID == nil && blind?.mutation.clearTerminalOnSuccess == false, "selectable rows miss the attached worker")
        var state = TrackerCommandState(selectedID: "qm-master")
        guard let effects = state.effects(for: .delete(sessionID: "qm-master"), rows: all, currentTerminalSessionID: "qm-worker"),
              case .confirmDeleteThenMutation(let plan) = onlyEffect(effects) else {
            fail("deleting a master produced no confirmation")
        }
        expect(plan.mutation.switchToSessionID == "qm-next" && plan.mutation.switchBeforeMutation, "the full list switches away from the attached worker first")
    }

    /// Recovery is a master or a shell: attaching a worker would switch a headless one to its TUI, so a worker next in the full list
    /// (another master's, here) is skipped, in the same order rules, and a stopped worker is never continued.
    private static func deleteRecoveryNeverLandsOnAWorker() {
        let all = [
            trackerSession(id: "a", role: "master"),
            trackerSession(id: "a-w", role: "worker", parentID: "a"),
            trackerSession(id: "b-w", role: "worker", parentID: "b"),
            trackerSession(id: "b", role: "master"),
            trackerSession(id: "b-stopped", role: "worker", lifecycle: "stopped", parentID: "b"),
        ]
        // Deleting master `b` while attached to its worker: the neighbours before it in the list are workers, `a` is the nearest master.
        let masterPlan = TrackerCommandState.deletePlan(sessionID: "b", sessions: all, currentTerminalSessionID: "b-w")
        expect(masterPlan?.mutation.switchToSessionID == "a", "a master's delete recovers to a master, got \(String(describing: masterPlan?.mutation.switchToSessionID))")
        // Deleting master `a` while attached: the next in the list is its own worker, then another master's worker, then `b`.
        let first = TrackerCommandState.deletePlan(sessionID: "a", sessions: all, currentTerminalSessionID: "a")
        expect(first?.mutation.switchToSessionID == "b", "workers are skipped on the way to the next master, got \(String(describing: first?.mutation.switchToSessionID))")
        // Deleting an attached worker recovers to a master or a shell.
        let withShell = all + [trackerSession(id: "sh", role: "shell")]
        let workerPlan = TrackerCommandState.deletePlan(sessionID: "b-w", sessions: withShell, currentTerminalSessionID: "b-w")
        expect(workerPlan?.mutation.switchToSessionID == "a", "a worker's delete recovers to the nearest master or shell, got \(String(describing: workerPlan?.mutation.switchToSessionID))")
        let shellPlan = TrackerCommandState.deletePlan(sessionID: "sh", sessions: withShell, currentTerminalSessionID: "sh")
        expect(shellPlan?.mutation.switchToSessionID == "b", "a shell's delete recovers to a master, never a worker, got \(String(describing: shellPlan?.mutation.switchToSessionID))")
        // A stopped master is continued, a stopped worker never is.
        let stoppedOnly = [
            trackerSession(id: "a", role: "master"),
            trackerSession(id: "x-stopped", role: "worker", lifecycle: "stopped", parentID: "x"),
        ]
        let none = TrackerCommandState.deletePlan(sessionID: "a", sessions: stoppedOnly, currentTerminalSessionID: "a")
        expect(none?.mutation.switchToSessionID == nil && none?.mutation.clearTerminalOnSuccess == true, "nothing but workers left gives no target and clears the terminal")
        let stoppedMaster = [
            trackerSession(id: "a", role: "master"),
            trackerSession(id: "m-stopped", role: "master", lifecycle: "stopped"),
        ]
        let cont = TrackerCommandState.deletePlan(sessionID: "a", sessions: stoppedMaster, currentTerminalSessionID: "a")
        expect(cont?.mutation.switchToSessionID == "m-stopped" && cont?.mutation.switchBeforeMutationIntent == .continueSession, "a stopped master is still a continue target")
    }

    private static func activationCommandEmitsTypedEffects() {
        var focusState = TrackerCommandState(selectedID: "qm-current")
        let focusRows = [
            trackerSession(id: "qm-current"),
        ]
        guard let focusEffects = focusState.effects(
            for: .activate(openedID: nil),
            rows: focusRows,
            currentTerminalSessionID: "qm-current"
        ) else {
            fail("focus activation produced no effects")
        }
        guard case .focusCurrentTerminal = onlyEffect(focusEffects) else {
            fail("focus activation effect was \(focusEffects)")
        }

        var switchState = TrackerCommandState(selectedID: "qm-next")
        let switchRows = [
            trackerSession(id: "qm-current"),
            trackerSession(id: "qm-next"),
        ]
        guard let switchEffects = switchState.effects(
            for: .activate(openedID: nil),
            rows: switchRows,
            currentTerminalSessionID: "qm-current"
        ) else {
            fail("switch activation produced no effects")
        }
        guard case .switchSession(let sessionID) = onlyEffect(switchEffects) else {
            fail("switch activation effect was \(switchEffects)")
        }
        expect(sessionID == "qm-next", "switch activation targeted \(sessionID)")

        var continueState = TrackerCommandState(selectedID: "qm-stopped")
        let continueRows = [
            trackerSession(id: "qm-stopped", state: "stopped", lifecycle: "stopped"),
        ]
        guard let continueEffects = continueState.effects(
            for: .activate(openedID: nil),
            rows: continueRows,
            currentTerminalSessionID: nil
        ) else {
            fail("continue activation produced no effects")
        }
        expect(continueEffects.count == 2, "continue activation effect count was \(continueEffects.count)")
        guard case .continueSession(let mutation) = continueEffects[0] else {
            fail("continue activation first effect was \(continueEffects)")
        }
        expect(mutation.label == "continue qm-stopped", "continue label was \(mutation.label)")
        expect(mutation.switchToSessionID == "qm-stopped", "continue should switch to resumed session")
        assertRequest(mutation.request, method: "continue", data: ["session_id": "qm-stopped"])
        guard case .focusCurrentTerminal = continueEffects[1] else {
            fail("continue activation second effect was \(continueEffects)")
        }
    }

    private static func beginRecolorSelectsTargetAndReportsStatus() {
        let rows = [
            trackerSession(id: "qm-one", displayColor: "magenta", repoColor: "green"),
            trackerSession(id: "qm-two"),
        ]
        var state = TrackerCommandState(selectedID: "qm-one")

        let status = state.beginRecolor(scope: .session, rows: rows, currentTerminalSessionID: nil)

        expect(status == "recolor session qm-one: magenta", "begin recolor status was \(String(describing: status))")
        expect(state.selectedID == "qm-one", "begin recolor should keep selected target")
        expect(state.recolorEdit?.target.sessionID == "qm-one", "begin recolor should install inline edit")
        expect(state.recolorEdit?.previewColor == "magenta", "begin recolor should preview current session color")
    }

    private static func recolorCommandsEmitStatusAndMutationEffects() {
        let rows = [
            trackerSession(id: "qm-one", repoIdentity: "/repo/.git", displayColor: "magenta", repoColor: "green"),
        ]
        var state = TrackerCommandState(selectedID: "qm-one")

        guard let beginEffects = state.effects(
            for: .beginRecolor(.session),
            rows: rows,
            currentTerminalSessionID: nil
        ) else {
            fail("begin recolor produced no effects")
        }
        guard case .showStatus(let beginStatus) = onlyEffect(beginEffects) else {
            fail("begin recolor effect was \(beginEffects)")
        }
        expect(beginStatus == "recolor session qm-one: magenta", "begin status was \(beginStatus)")

        guard let previewEffects = state.effects(
            for: .applyInlineRecolor(.right),
            rows: rows,
            currentTerminalSessionID: nil
        ) else {
            fail("preview recolor produced no effects")
        }
        guard case .showStatus(let previewStatus) = onlyEffect(previewEffects) else {
            fail("preview recolor effect was \(previewEffects)")
        }
        expect(previewStatus == "recolor session qm-one: cyan", "preview status was \(previewStatus)")

        guard let confirmEffects = state.effects(
            for: .applyInlineRecolor(.confirm),
            rows: rows,
            currentTerminalSessionID: nil
        ) else {
            fail("confirm recolor produced no effects")
        }
        guard case .sendMutation(let mutation) = onlyEffect(confirmEffects) else {
            fail("confirm recolor effect was \(confirmEffects)")
        }
        expect(mutation.label == "recolor session qm-one", "confirm label was \(mutation.label)")
        assertRequest(mutation.request, method: "recolor", data: [
            "scope": "session",
            "session_id": "qm-one",
            "color": "cyan",
        ])
    }

    private static func inlineRecolorPreviewsConfirmsAndCancels() {
        let rows = [
            trackerSession(id: "qm-one", repoIdentity: "/repo/.git", displayColor: "magenta", repoColor: "green"),
        ]
        var state = TrackerCommandState(selectedID: "qm-one")
        _ = state.beginRecolor(scope: .session, rows: rows, currentTerminalSessionID: nil)

        guard case .status(let preview)? = state.applyInlineRecolorCommand(.right) else {
            fail("right did not produce preview status")
        }
        expect(preview == "recolor session qm-one: cyan", "right preview status was \(preview)")
        expect(state.recolorEdit?.previewColor == "cyan", "right should update preview color")

        guard case .mutation(let mutation)? = state.applyInlineRecolorCommand(.confirm) else {
            fail("confirm did not produce mutation")
        }
        expect(state.recolorEdit == nil, "confirm should clear inline edit")
        expect(mutation.label == "recolor session qm-one", "confirm label was \(mutation.label)")
        assertRequest(mutation.request, method: "recolor", data: [
            "scope": "session",
            "session_id": "qm-one",
            "color": "cyan",
        ])

        _ = state.beginRecolor(scope: .repo, rows: rows, currentTerminalSessionID: nil)
        guard case .status(let cancel)? = state.applyInlineRecolorCommand(.cancel) else {
            fail("cancel did not produce status")
        }
        expect(cancel == "recolor cancelled", "cancel status was \(cancel)")
        expect(state.recolorEdit == nil, "cancel should clear inline edit")
    }

    private static func trackerSession(
        id: String,
        repoIdentity: String = "/repo/.git",
        displayColor: String = "",
        repoColor: String = "",
        role: String = "master",
        state: String = "idle",
        lifecycle: String = "active",
        parentID: String = ""
    ) -> TrackerSession {
        TrackerSession(
            id: id,
            title: id,
            repoIdentity: repoIdentity,
            repoName: "repo",
            repoColor: repoColor,
            displayColor: displayColor,
            agent: "codex",
            role: role,
            state: state,
            lifecycle: lifecycle,
            parentID: parentID
        )
    }

    private static func assertRequest(
        _ request: ServeMutationRequest?,
        method: String,
        data: [String: String]
    ) {
        guard let request else {
            fail("request was nil")
        }
        expect(request.method == method, "method was \(request.method), want \(method)")
        expect(request.data == data, "data was \(request.data), want \(data)")
    }

    private static func onlyEffect(_ effects: [TrackerEffect]) -> TrackerEffect {
        expect(effects.count == 1, "effect count was \(effects.count)")
        return effects[0]
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("TrackerCommandStateTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
