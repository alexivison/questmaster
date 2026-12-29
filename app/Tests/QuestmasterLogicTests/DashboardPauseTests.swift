import Foundation
import QuestmasterCore
import Testing

/// Pausing from the Battle Report (`s`, `S`, the row menu, `session.interrupt`): which rows can be paused, what is sent and what the user is told.
/// On the main actor: a `DashboardStore` rebuilds on the main queue.
@MainActor
struct DashboardPauseTests {
    private static func session(
        _ id: String, of parent: String = "", state: String = "working", compacting: Bool = false, title: String? = nil
    ) -> TrackerSession {
        var session = TrackerSession(
            id: id, title: title ?? id, repoName: "A", agent: "claude", role: parent.isEmpty ? "master" : "worker", state: state, parentID: parent
        )
        if compacting {
            session.compacting = TrackerCompacting(since: Date(timeIntervalSince1970: 0), trigger: "manual")
        }
        return session
    }

    @MainActor private final class Fixture {
        let store = DashboardStore()
        var requests: [DashboardPauseRequest] = []
        var sent: [[String: Any]] = []

        init(_ sessions: [TrackerSession]) {
            store.pause.onRequest = { [unowned self] request, mutation in
                requests.append(request)
                sent.append(mutation.jsonObject(id: "id"))
            }
            sync(sessions)
        }

        func sync(_ sessions: [TrackerSession]) {
            _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: sessions)], isVisible: true)
            store.flushPendingRebuild()
        }

        /// Puts the cursor on `id` and presses `character`.
        func press(_ character: String, on id: String, isRepeat: Bool = false) -> DashboardKeyAction {
            store.navigator.select(id)
            return store.handle(keyPress(character), isRepeat: isRepeat)
        }
    }

    private static func asked(_ id: String, group: Bool = false) -> DashboardPauseRequest {
        DashboardPauseRequest(sessionID: id, includeWorkers: group)
    }

    // MARK: - The keys

    @Test static func sPausesTheCursorsSessionAndSAMasterWithItsWorkers() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        expect(fixture.press("s", on: "m1") == .none, "the page asks for the pause itself")
        _ = fixture.press("s", on: "w1")
        _ = fixture.press("S", on: "m1")
        expect(fixture.requests == [asked("m1"), asked("w1"), asked("m1", group: true)], "\(fixture.requests)")
    }

    @Test static func sOnAWorkerDoesNothingWithShift() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        _ = fixture.press("S", on: "w1")
        expect(fixture.requests.isEmpty, "\(fixture.requests)")
    }

    @Test static func onlyARunningTurnIsPaused() {
        for state in ["working", "blocked", "needs_input"] {
            let fixture = Fixture([session("m1", state: state)])
            _ = fixture.press("s", on: "m1")
            expect(fixture.requests == [asked("m1")], "\(state) is mid-turn")
        }
        for state in ["idle", "done", "error", "stopped", "starting"] {
            let fixture = Fixture([session("m1", state: state)])
            _ = fixture.press("s", on: "m1")
            _ = fixture.press("S", on: "m1")
            expect(fixture.requests.isEmpty, "\(state) has no turn to stop")
        }
        let compacting = Fixture([session("m1", state: "idle", compacting: true)])
        _ = compacting.press("s", on: "m1")
        expect(compacting.requests == [asked("m1")], "a compaction is a running turn")
    }

    @Test static func theGroupAppliesWhileAnyOfItRuns() {
        let fixture = Fixture([session("m1", state: "idle"), session("w1", of: "m1", state: "idle"), session("w2", of: "m1")])
        _ = fixture.press("s", on: "m1")
        _ = fixture.press("s", on: "w1")
        expect(fixture.requests.isEmpty, "neither the idle master nor the idle worker")
        _ = fixture.press("S", on: "m1")
        expect(fixture.requests == [asked("m1", group: true)], "but one worker runs")
    }

    @Test static func aWorkerAStatusFilterHidesStillCounts() {
        let fixture = Fixture([session("m1", state: "idle"), session("w1", of: "m1", state: "idle")])
        fixture.store.toggleStatusFilter(.idle)
        fixture.sync([session("m1", state: "idle"), session("w1", of: "m1")])
        _ = fixture.press("S", on: "m1")
        expect(fixture.requests == [asked("m1", group: true)], "\(fixture.requests)")
    }

    @Test static func aHiddenWorkersTurnRedrawsTheMastersMenu() throws {
        let fixture = Fixture([session("m1", state: "idle"), session("w1", of: "m1", state: "idle")])
        fixture.store.toggleStatusFilter(.idle)
        let before = try #require(fixture.store.page.groups.first)
        fixture.sync([session("m1", state: "idle"), session("w1", of: "m1")])
        let after = try #require(fixture.store.page.groups.first)
        expect(after.workers.isEmpty && !after.drawsSameAs(before), "the card draws again: its master can now pause the group")
    }

    @Test static func theSidebarThePaneAndTheFieldTakeNoPause() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        for focus in [DashboardArea.sidebar, .detail] {
            fixture.store.navigator.focus(focus)
            expect(fixture.store.navigator.area == focus, "the keys are in \(focus)")
            _ = fixture.store.handle(keyPress("s"))
            _ = fixture.store.handle(keyPress("S"))
        }
        fixture.store.navigator.focus(.sessions)
        _ = fixture.store.handle(keyPress("i"))
        expect(fixture.store.navigator.area == .compose, "the field has the keys")
        _ = fixture.store.handle(keyPress("s"))
        _ = fixture.store.composeKey(keyPress("s"))
        expect(fixture.requests.isEmpty, "\(fixture.requests)")
    }

    @Test static func aHeldKeyOrAPauseStillOutSendsNothingMore() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        _ = fixture.press("s", on: "m1", isRepeat: true)
        expect(fixture.requests.isEmpty, "a repeat is not a press")
        _ = fixture.press("s", on: "m1")
        _ = fixture.press("s", on: "m1")
        expect(fixture.requests == [asked("m1")], "one at a time")
        _ = fixture.press("s", on: "w1")
        _ = fixture.press("S", on: "m1")
        expect(fixture.requests.count == 3, "another session and the group are their own")
        _ = fixture.store.finishPause(asked("m1"), result: .success(SessionInterruptPayload(sessionID: "m1", results: [])))
        _ = fixture.press("s", on: "m1")
        expect(fixture.requests.count == 4, "and again once the reply is in")
    }

    // MARK: - The row menu

    @Test static func theMenuOffersWhatTheRowCanPause() {
        func titles(_ fixture: Fixture, _ id: String) -> [String] {
            let options = fixture.store.page.groups[0].pauseOptions(for: id)
            return RowMenu.dashboardRow(editsRepo: false, cardForm: .expanded, pause: options)
                .sections.flatMap { $0.map(\.title) }.filter { $0.hasPrefix("Pause") }
        }
        let running = Fixture([session("m1"), session("w1", of: "m1", state: "idle")])
        expect(titles(running, "m1") == ["Pause Session", "Pause Session And Workers"], "a running master with workers")
        expect(titles(running, "w1").isEmpty, "an idle worker")
        let workerOnly = Fixture([session("m1", state: "idle"), session("w1", of: "m1")])
        expect(titles(workerOnly, "m1") == ["Pause Session And Workers"], "only a worker runs")
        expect(titles(workerOnly, "w1") == ["Pause Session"], "a worker has no group")
        let alone = Fixture([session("m1")])
        expect(titles(alone, "m1") == ["Pause Session"], "a master with no workers has no group item")
    }

    @Test static func aMenuItemSelectsItsRowAndPauses() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        expect(fixture.store.runRowMenu(.pause(includeWorkers: false), on: "w1") == .none, "the page does it itself")
        expect(fixture.store.navigator.cursorID == "w1", "the row is selected")
        _ = fixture.store.runRowMenu(.pause(includeWorkers: true), on: "m1")
        expect(fixture.requests == [asked("w1"), asked("m1", group: true)], "\(fixture.requests)")
    }

    // MARK: - The message field's buttons

    @Test static func pauseTakesTheQuillsPlaceWhileTheShownTurnRuns() throws {
        func buttons(_ sessions: [TrackerSession], on id: String, draft: String = "") throws -> DashboardComposeButtons {
            let fixture = Fixture(sessions)
            fixture.store.navigator.select(id)
            let pane = try #require(fixture.store.pane)
            expect(pane.entry.id == id, "the pane shows \(id)")
            return DashboardComposeButtons(pause: pane.pause, draft: draft)
        }
        let running = [session("m1"), session("w1", of: "m1")]
        let master = try buttons(running, on: "m1")
        expect(master.pausesSession && master.pausesGroup, "both run")
        let worker = try buttons(running, on: "w1")
        expect(worker.pausesSession && !worker.pausesGroup, "a worker has no group")
        let written = try buttons(running, on: "m1", draft: "hello")
        expect(!written.pausesSession && written.pausesGroup, "text to send brings the quill back")
        let blank = try buttons(running, on: "m1", draft: " \n")
        expect(blank.pausesSession, "blank text is nothing to send")
        let alone = try buttons([session("m1"), session("w1", of: "m1", state: "idle")], on: "m1")
        expect(alone.pausesSession && !alone.pausesGroup, "no worker runs")
        let workerOnly = try buttons([session("m1", state: "idle"), session("w1", of: "m1")], on: "m1")
        expect(!workerOnly.pausesSession && workerOnly.pausesGroup, "only a worker runs")
    }

    @Test static func theButtonsFollowTheTurnAndPauseTheShownSession() throws {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        fixture.store.navigator.select("m1")
        fixture.store.pauseShown(includeWorkers: false)
        fixture.store.pauseShown(includeWorkers: true)
        expect(fixture.requests == [asked("m1"), asked("m1", group: true)], "\(fixture.requests)")
        fixture.sync([session("m1", state: "idle"), session("w1", of: "m1", state: "idle")])
        let pane = try #require(fixture.store.pane)
        expect(!pane.pause.session && !pane.pause.workersRunning, "both turns ended")
        fixture.store.pauseShown(includeWorkers: false)
        fixture.store.pauseShown(includeWorkers: true)
        expect(fixture.requests.count == 2, "nothing left to stop")
    }

    @Test static func escInTheFieldPausesAndKeepsTheKeys() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        fixture.store.navigator.select("m1")
        _ = fixture.store.handle(keyPress("i"))
        let esc = keyPress("\u{1b}", keyCode: 53)
        expect(fixture.store.composeKey(esc) == .pause(includeWorkers: false), "Esc")
        expect(fixture.store.composeKey(keyPress("[", [.control], keyCode: 33)) == .pause(includeWorkers: false), "⌃[ is Esc, as in a terminal")
        expect(fixture.store.composeKey(keyPress("\u{1b}", [.shift], keyCode: 53)) == .pause(includeWorkers: true), "⇧Esc")
        expect(fixture.store.composeKey(esc, isRepeat: true) == .ignore, "a held Esc pauses once")
        expect(fixture.store.navigator.area == .compose, "the field keeps the keys")
        fixture.store.navigator.moveArea(.left)
        expect(fixture.store.navigator.area == .sessions, "⇧⌘H gives them to the list")
    }

    // MARK: - The wire

    @Test static func theRequestNamesTheSessionAndAsksForWorkersOnlyForTheGroup() throws {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        _ = fixture.press("s", on: "m1")
        _ = fixture.press("S", on: "m1")
        let single = try fixture.sent.at(0), group = try fixture.sent.at(1)
        expect(single["method"] as? String == "session.interrupt" && group["method"] as? String == "session.interrupt", "the method")
        let singleData = try #require(single["data"] as? [String: Any]), groupData = try #require(group["data"] as? [String: Any])
        expect(singleData["session_id"] as? String == "m1" && singleData["include_workers"] == nil, "\(singleData)")
        expect(groupData["session_id"] as? String == "m1" && groupData["include_workers"] as? Bool == true, "\(groupData)")
    }

    @Test static func theReplyDecodesEveryOutcome() throws {
        let json = """
        {"session_id":"m1","results":[
          {"session_id":"m1","outcome":"interrupted"},
          {"session_id":"w1","outcome":"requested","reason":"Not confirmed."},
          {"session_id":"w2","outcome":"idle"},
          {"session_id":"w3","outcome":"refused","reason":"A dialog is open."},
          {"session_id":"w4","outcome":"something new"}
        ]}
        """
        let payload = try JSONDecoder().decode(SessionInterruptPayload.self, from: Data(json.utf8))
        expect(payload.sessionID == "m1" && payload.results.map(\.outcome) == [.interrupted, .requested, .idle, .refused, .requested], "\(payload)")
        expect(payload.results[1].reason == "Not confirmed.", "the reason is the daemon's")
    }

    // MARK: - The message handed back

    @Test static func theStoppedMessageReturnsToItsSessionsDraft() {
        let fixture = Fixture([session("m1"), session("w1", of: "m1")])
        fixture.store.compose.setDraft("half written", for: "m1")
        _ = fixture.press("S", on: "m1")
        let notice = fixture.store.finishPause(asked("m1", group: true), result: .success(SessionInterruptPayload(sessionID: "m1", results: [
            .init(sessionID: "m1", outcome: .interrupted, reason: "Taken out.", restoredText: "add a test\nthen run it"),
            .init(sessionID: "w1", outcome: .interrupted, reason: "Taken out.", restoredText: "check the docs"),
        ])))
        expect(notice == nil, "the user sees the text in the field: \(String(describing: notice))")
        expect(fixture.store.compose.draft(for: "m1") == "add a test\nthen run it\nhalf written", "before the draft")
        expect(fixture.store.compose.draft(for: "w1") == "check the docs", "each session's own")
    }

    @Test static func anUnconfirmedPauseStillHandsTheTextBackAndSaysSo() {
        let fixture = Fixture([session("m1", title: "Planner")])
        let notice = fixture.store.finishPause(asked("m1"), result: .success(SessionInterruptPayload(sessionID: "m1", results: [
            .init(sessionID: "m1", outcome: .requested, reason: "Its box did not read empty.", restoredText: "add a test"),
        ])))
        expect(notice == DashboardPauseNotice("Pause requested for Planner: Its box did not read empty."), "\(String(describing: notice))")
        expect(fixture.store.compose.draft(for: "m1") == "add a test", "the text")
    }

    @Test static func theSentBubbleOfTheMessageHandedBackGoes() {
        let compose = DashboardCompose()
        compose.setDraft("add a test", for: "m1")
        _ = compose.begin(sessionID: "m1", showsBubble: true)
        compose.finish(sessionID: "m1", result: .success(SessionSendPayload(sessionID: "m1", delivery: "submitted")))
        expect(compose.pending(for: "m1").count == 1, "sent, not yet in the conversation")
        compose.takeBack("add a test", for: "m1")
        expect(compose.pending(for: "m1").isEmpty, "it is in the field, not also in the chat")
        expect(compose.draft(for: "m1") == "add a test", "the draft")
    }

    // MARK: - What the user is told

    private static func told(_ results: [SessionInterruptResult], group: Bool = false) -> DashboardPauseNotice? {
        let fixture = Fixture([
            session("m1", title: "Planner"), session("w1", of: "m1", title: "Tests"), session("w2", of: "m1", title: "Docs"),
            session("w3", of: "m1", title: ""),
        ])
        return fixture.store.finishPause(asked("m1", group: group), result: .success(SessionInterruptPayload(sessionID: "m1", results: results)))
    }

    @Test static func idleAndAnInterruptWithNoReasonAreSilent() {
        expect(told([.init(sessionID: "m1", outcome: .interrupted), .init(sessionID: "w1", outcome: .idle)], group: true) == nil, "nothing to say")
        expect(told([.init(sessionID: "m1", outcome: .interrupted, reason: " "), .init(sessionID: "w1", outcome: .idle, reason: "Idle.")]) == nil, "nor here")
    }

    @Test static func anInterruptWithAReasonReadsAsASuccess() {
        let message = told([
            .init(sessionID: "m1", outcome: .interrupted, reason: "Queued messages were stopped too."),
            .init(sessionID: "w1", outcome: .interrupted),
            .init(sessionID: "w2", outcome: .interrupted, reason: "A message may not have been read."),
            .init(sessionID: "w3", outcome: .interrupted, reason: "Queued messages were stopped too."),
        ], group: true)
        expect(
            message == DashboardPauseNotice(
                "Paused Planner, w3: Queued messages were stopped too.\nPaused Docs: A message may not have been read.", isSuccess: true
            ),
            "a line for each reason: \(String(describing: message))"
        )
    }

    @Test static func aRefusalBesideASuccessMakesOneFailureMessage() {
        let message = told([
            .init(sessionID: "m1", outcome: .interrupted, reason: "Queued messages were stopped too."),
            .init(sessionID: "w1", outcome: .refused, reason: "A dialog is open."),
        ], group: true)
        expect(
            message == DashboardPauseNotice("Paused Planner: Queued messages were stopped too.\nCould not pause Tests: A dialog is open."),
            "\(String(describing: message))"
        )
    }

    @Test static func refusedAndRequestedSayWhy() {
        expect(
            told([.init(sessionID: "m1", outcome: .refused, reason: "A dialog is open.")])
                == DashboardPauseNotice("Could not pause Planner: A dialog is open."),
            "refused"
        )
        expect(
            told([.init(sessionID: "m1", outcome: .requested, reason: "Not confirmed.")])
                == DashboardPauseNotice("Pause requested for Planner: Not confirmed."),
            "requested"
        )
        expect(told([.init(sessionID: "m1", outcome: .requested)]) == DashboardPauseNotice("Pause requested for Planner."), "no reason, no colon")
    }

    @Test static func aGroupGetsOneMessageNamingTheSessionsConcerned() {
        let message = told([
            .init(sessionID: "m1", outcome: .interrupted),
            .init(sessionID: "w1", outcome: .refused, reason: "A dialog is open."),
            .init(sessionID: "w2", outcome: .requested, reason: "Not confirmed."),
            .init(sessionID: "w3", outcome: .refused, reason: "A dialog is open."),
        ], group: true)
        expect(
            message == DashboardPauseNotice("Could not pause Tests, w3: A dialog is open.\nPause requested for Docs: Not confirmed."),
            "one line for each outcome and reason, a session with no title by its ID: \(String(describing: message))"
        )
    }

    @Test static func aFailedMutationReadsLikeAnyOther() {
        let fixture = Fixture([session("m1", title: "Planner")])
        let error = ServeClientError.unknownMethod("session.interrupt")
        expect(
            fixture.store.finishPause(asked("m1"), result: .failure(error))
                == DashboardPauseNotice("Could not pause Planner: unknown method \"session.interrupt\""),
            "an older daemon"
        )
        expect(
            fixture.store.finishPause(asked("m1", group: true), result: .failure(error))
                == DashboardPauseNotice("Could not pause Planner and its workers: unknown method \"session.interrupt\""),
            "a group"
        )
    }
}
