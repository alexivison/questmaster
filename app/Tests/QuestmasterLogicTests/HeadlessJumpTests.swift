import Foundation
import QuestmasterCore

struct HeadlessJumpTests {
    static func run() {
        theRowDecodesItsModeModelAndEffort()
        aRowWithoutModeDecodesEmpty()
        onlyAHeadlessRowNeedsTheTUI()
        anExplicitJumpToARunningHeadlessWorkerSwitchesItToTheTUI()
        aStoppedHeadlessWorkerSwitchesToTheTUIToo()
        onlyAStoppedHeadlessWorkerRestartsOnTheSwitch()
        otherJumpsKeepTheirAction()
        recoveryAndRestoreKeepTheSwitchIntent()
        theTrackerActivatesAHeadlessWorkerThroughTheTUISwitch()
        theGateWaitsForTheRowAfterTheMutationSucceeds()
        theGateLiftsWhenTheRowReportsItsTUI()
        theRowOutranksAFailedMutation()
        aFailedMutationLiftsTheGateAndShowsTheSession()
        theTimeoutLiftsTheGateAndShowsTheSession()
        aDeletedWorkerLiftsTheGateWithNothingToShow()
        theTUIRequestNamesTheSession()
        print("HeadlessJumpTests: all tests passed")
    }

    private static func session(
        _ id: String,
        mode: String,
        state: String = "working",
        lifecycle: String = "active",
        role: String = "worker"
    ) -> TrackerSession {
        TrackerSession(
            id: id, title: id, repoName: "Repo", agent: "claude", role: role, state: state, lifecycle: lifecycle,
            parentID: role == "worker" ? "qm-master" : "", mode: mode
        )
    }

    private static func theRowDecodesItsModeModelAndEffort() {
        let json = """
        {"id": "qm-w", "status": "active", "worker_count": 0, "elapsed_ms": 0, "agent": "claude", "parent_id": "qm-m",
         "mode": "headless", "model": "claude-sonnet-5-5", "reasoning_effort": "medium"}
        """
        guard let row = try? JSONDecoder().decode(TrackerSession.self, from: Data(json.utf8)) else {
            fail("a headless row should decode")
        }
        expect(row.mode == "headless", "mode did not decode, got \(row.mode)")
        expect(row.model == "claude-sonnet-5-5", "model did not decode, got \(row.model)")
        expect(row.reasoningEffort == "medium", "reasoning_effort did not decode, got \(row.reasoningEffort)")
    }

    private static func aRowWithoutModeDecodesEmpty() {
        let json = #"{"id": "qm-sh", "status": "active", "worker_count": 0, "elapsed_ms": 0}"#
        guard let row = try? JSONDecoder().decode(TrackerSession.self, from: Data(json.utf8)) else {
            fail("a plain terminal row should decode")
        }
        expect(row.mode.isEmpty && row.model.isEmpty && row.reasoningEffort.isEmpty, "omitted mode, model and effort should decode empty")
        expect(!HeadlessJump.needsTUI(row) && !HeadlessJump.runsAsTUI(row), "a plain terminal is neither headless nor a TUI")
    }

    private static func onlyAHeadlessRowNeedsTheTUI() {
        expect(HeadlessJump.needsTUI(session("w", mode: "headless")), "a headless row needs the TUI")
        expect(!HeadlessJump.needsTUI(session("w", mode: "tui")), "a TUI row does not")
        expect(!HeadlessJump.needsTUI(session("m", mode: "", role: "master")), "a row without a mode does not")
        expect(HeadlessJump.runsAsTUI(session("w", mode: "tui")), "a TUI row runs as a TUI")
        expect(!HeadlessJump.runsAsTUI(session("w", mode: "headless")), "a headless row does not")
    }

    private static func anExplicitJumpToARunningHeadlessWorkerSwitchesItToTheTUI() {
        let headless = session("qm-w", mode: "headless")
        expect(
            TrackerActivationDecision.action(for: headless, currentTerminalSessionID: "qm-other") == .switchToTUI,
            "a jump to a headless worker should switch it to its TUI"
        )
        expect(
            TrackerActivationDecision.action(for: headless, currentTerminalSessionID: nil) == .switchToTUI,
            "a jump with nothing attached should switch it too"
        )
        expect(
            TrackerActivationDecision.action(for: headless, currentTerminalSessionID: "qm-w") == .switchToTUI,
            "a jump to the headless worker already shown (restored at launch) should switch it, not just focus"
        )
        for state in ["idle", "needs-input", "done", "blocked"] {
            expect(
                TrackerActivationDecision.action(for: session("qm-w", mode: "headless", state: state), currentTerminalSessionID: nil) == .switchToTUI,
                "a headless worker in state \(state) should switch to its TUI"
            )
        }
    }

    /// The backend continues a stopped headless worker directly as a TUI, so its jump ends in a TUI like any other.
    private static func aStoppedHeadlessWorkerSwitchesToTheTUIToo() {
        for (state, lifecycle) in [("stopped", "stopped"), ("exited", "exited"), ("idle", "stopped")] {
            let stopped = session("qm-w", mode: "headless", state: state, lifecycle: lifecycle)
            for current in [nil, "qm-other", "qm-w"] {
                expect(
                    TrackerActivationDecision.action(for: stopped, currentTerminalSessionID: current) == .switchToTUI,
                    "a stopped headless worker (\(state)/\(lifecycle)) should switch to its TUI, current \(String(describing: current))"
                )
            }
        }
    }

    private static func onlyAStoppedHeadlessWorkerRestartsOnTheSwitch() {
        expect(HeadlessJump.restartsOnSwitch(session("w", mode: "headless", state: "stopped", lifecycle: "stopped")), "a stopped headless worker restarts")
        expect(HeadlessJump.restartsOnSwitch(session("w", mode: "headless", state: "exited", lifecycle: "exited")), "an exited headless worker restarts")
        expect(!HeadlessJump.restartsOnSwitch(session("w", mode: "headless")), "a running headless worker is switched in place")
        expect(!HeadlessJump.restartsOnSwitch(session("w", mode: "tui", state: "stopped", lifecycle: "stopped")), "a stopped TUI worker is continued, not switched")
        expect(!HeadlessJump.restartsOnSwitch(session("m", mode: "", state: "stopped", lifecycle: "stopped", role: "master")), "a stopped master is not a headless worker")
    }

    private static func otherJumpsKeepTheirAction() {
        let tui = session("qm-w", mode: "tui")
        expect(TrackerActivationDecision.action(for: tui, currentTerminalSessionID: "qm-other") == .switchSession, "a TUI worker should switch")
        expect(TrackerActivationDecision.action(for: tui, currentTerminalSessionID: "qm-w") == .focusCurrentSession, "the attached TUI worker should focus")
        let stoppedTUI = session("qm-w", mode: "tui", state: "stopped", lifecycle: "stopped")
        expect(TrackerActivationDecision.action(for: stoppedTUI, currentTerminalSessionID: nil) == .continueSession, "a stopped TUI worker should continue")
        let master = session("qm-m", mode: "tui", role: "master")
        expect(TrackerActivationDecision.action(for: master, currentTerminalSessionID: nil) == .switchSession, "a master should switch")
        let shell = session("qm-sh", mode: "", role: "shell")
        expect(TrackerActivationDecision.action(for: shell, currentTerminalSessionID: nil) == .switchSession, "a shell should switch")
    }

    /// Delete recovery and the launch restore pick a session without a jump, so they ask for the intent, which a headless
    /// worker leaves as a plain switch. Delete recovery never picks a worker at all.
    private static func recoveryAndRestoreKeepTheSwitchIntent() {
        expect(
            TrackerActivationDecision.intent(for: session("qm-w", mode: "headless")) == .switchSession,
            "a headless worker's intent stays a plain switch, so recovery and restore never switch it to its TUI"
        )
        let rows = [session("qm-a", mode: "tui", role: "master"), session("qm-w", mode: "headless"), session("qm-b", mode: "tui", role: "master")]
        let target = TrackerSelection.switchBeforeDeleteTarget(deleted: rows[0], sessions: rows, currentTerminalSessionID: "qm-a")
        expect(
            target == TrackerDeleteRecoveryTarget(sessionID: "qm-b", intent: .switchSession),
            "delete recovery skips a headless worker for the next master, got \(String(describing: target))"
        )
        let onlyWorkers = [rows[0], rows[1]]
        expect(
            TrackerSelection.switchBeforeDeleteTarget(deleted: onlyWorkers[0], sessions: onlyWorkers, currentTerminalSessionID: "qm-a") == nil,
            "delete recovery never lands on a worker, even when it is all that is left"
        )
    }

    private static func theTrackerActivatesAHeadlessWorkerThroughTheTUISwitch() {
        let rows = [session("qm-master", mode: "tui", role: "master"), session("qm-w", mode: "headless"), session("qm-t", mode: "tui")]
        var state = TrackerCommandState(selectedID: "qm-master")
        expect(
            state.effects(for: .activate(openedID: "qm-w"), rows: rows, currentTerminalSessionID: "qm-master") == [.switchToTUI("qm-w")],
            "activating a headless worker should switch it to its TUI"
        )
        expect(
            state.effects(for: .activate(openedID: "qm-t"), rows: rows, currentTerminalSessionID: "qm-master") == [.switchSession("qm-t")],
            "activating a TUI worker should switch as before"
        )
        // Moving the highlight selects a row and does nothing else.
        let moved = state.moveSelection(delta: 1, rows: rows, currentTerminalSessionID: "qm-master")
        expect(moved && state.selectedID == "qm-w", "a highlight move should select the headless row")
    }

    private static let rows = [session("qm-w", mode: "headless")]
    private static let tuiRows = [session("qm-w", mode: "tui")]

    private static func theGateWaitsForTheRowAfterTheMutationSucceeds() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        expect(gate.outcome(in: rows) == .waiting, "a fresh gate waits")
        gate.mutationSucceeded()
        expect(gate.outcome(in: rows) == .waiting, "a succeeded mutation still waits for the row to report its TUI")
        expect(gate.outcome(in: rows).failureDescription == nil && !gate.outcome(in: rows).showsSession, "waiting logs nothing and shows nothing yet")
    }

    private static func theGateLiftsWhenTheRowReportsItsTUI() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        expect(gate.outcome(in: tuiRows) == .ready, "the row reporting its TUI lifts the gate even while the mutation is in flight")
        gate.mutationSucceeded()
        expect(gate.outcome(in: tuiRows) == .ready, "and after the mutation succeeded")
        let ready = gate.outcome(in: tuiRows)
        expect(ready.failureDescription == nil && ready.showsSession, "ready logs nothing and shows the session")
    }

    private static func theRowOutranksAFailedMutation() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        gate.mutationFailed("reply lost to the exec")
        expect(gate.outcome(in: tuiRows) == .ready, "a worker that is a TUI is ready whatever the mutation said")
    }

    private static func aFailedMutationLiftsTheGateAndShowsTheSession() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        gate.mutationFailed("no launcher is listening")
        let outcome = gate.outcome(in: rows)
        expect(outcome == .failed("no launcher is listening"), "a failed mutation should lift the gate, got \(outcome)")
        expect(outcome.failureDescription == "no launcher is listening" && outcome.showsSession, "a failure is logged and the session shows as usual")
    }

    private static func theTimeoutLiftsTheGateAndShowsTheSession() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        gate.mutationSucceeded()
        gate.expire()
        let outcome = gate.outcome(in: rows)
        expect(outcome == .timedOut, "the timeout should lift the gate, got \(outcome)")
        expect(outcome.failureDescription?.contains("\(Int(HeadlessJumpGate.timeout))") == true && outcome.showsSession, "a timeout is logged with its length and the session shows as usual")
        var inFlight = HeadlessJumpGate(sessionID: "qm-w")
        inFlight.expire()
        expect(inFlight.outcome(in: rows) == .timedOut, "the timeout lifts the gate while the mutation is still in flight")
        expect(HeadlessJumpGate.timeout > ServeMutationTimeout.tuiBackendBound, "the veil outlasts the daemon's 60 s bound for the tui mutation")
        expect(HeadlessJumpGate.timeout <= ServeMutationTimeout.tui, "the veil gives up no later than the client's wait for the reply")
    }

    private static func aDeletedWorkerLiftsTheGateWithNothingToShow() {
        var gate = HeadlessJumpGate(sessionID: "qm-w")
        let outcome = gate.outcome(in: [session("qm-other", mode: "headless")])
        expect(outcome == .gone, "a worker missing from the tracker should lift the gate, got \(outcome)")
        expect(outcome.failureDescription != nil && !outcome.showsSession, "a deleted worker is logged and has nothing to show")
        gate.mutationFailed("session qm-w not found")
        let failedAndGone = gate.outcome(in: [])
        expect(failedAndGone == .gone, "a deleted worker is gone, not a failed switch, even when the mutation failed, got \(failedAndGone)")
        expect(!failedAndGone.showsSession, "and nothing is attached for it")
        gate.expire()
        expect(gate.outcome(in: []) == .gone, "a timeout does not outrank a missing row either")
        expect(gate.outcome(in: rows) == .failed("session qm-w not found"), "a failed mutation on a worker still listed is a failure")
    }

    private static func theTUIRequestNamesTheSession() {
        do {
            let request = try ServeMutationRequests.tui(sessionID: " qm-w ")
            let object = request.jsonObject(id: "tui") as NSDictionary
            expect(object["method"] as? String == "tui", "tui method mismatch")
            expect((object["data"] as? NSDictionary)?["session_id"] as? String == "qm-w", "tui session id should be trimmed")
            do {
                _ = try ServeMutationRequests.tui(sessionID: "  ")
                fail("a blank session id should be refused")
            } catch {}
        } catch {
            fail("tui request threw \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("HeadlessJumpTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
