import Foundation
import Observation
import QuestmasterCore

/// A Battle Report row compares what it draws, not the whole tracker row (`DashboardRow.Drawn`), so a push that changes only fields the page
/// does not draw leaves the page, and every view of it, as it was. These tests pin which fields of a tracker row are drawn, so a field a
/// view starts to read cannot be left out silently, and check what the store does with a push that changes nothing drawn.
struct DashboardRowDrawnTests {
    static func run() {
        everyFieldOfASessionIsListedAsDrawnOrNot()
        aDrawnFieldChangesTheRowAndAnUndrawnOneDoesNot()
        aMastersMessageTimeIsDrawn()
        theTurnsTimeIsDrawnFromTheSourceTheClockReads()
        everyFieldOfARowIsComparedOrIsTheSession()
        aPushThatChangesNothingDrawnLeavesThePageAndThePaneAlone()
        aDrawnChangeReachesThePageAndThePane()
        theReadsFollowTheLatestRowNotTheOneTheRowHolds()
        thePaneIsMadeAgainWhenItsInputsChange()
        theSummaryCountsTheRowsStatuses()
    }

    // MARK: - The field list

    /// What a view of the page reads of a tracker row, by field name. Each entry changes a row's `==`, given the field's own setup.
    private static let drawn: [String: Field] = [
        // The plate's title, the pane's plate and the accessibility label; the tab's session id.
        "id": Field { $0.id = "other" },
        // The group's right column lists the artifacts of its rows (the pane's Artifacts section reads them from the store's latest rows).
        "artifacts": Field {
            $0.artifacts = [ArtifactReference(kind: "html", path: "/tmp/a.html", label: "A", addedAt: "2026-12-01T00:00:00Z")]
        },
        "title": Field { $0.title = "Renamed" },
        // The agent's badge or mark on the portrait, and the tag on a pull request.
        "agent": Field { $0.agent = "codex" },
        // The portrait is the class's, or the familiar of the master's class, by role.
        "role": Field { $0.role = "worker" },
        "sessionClass": Field { $0.sessionClass = "rogue" },
        // The status classification: the ring, the state tag, the summary, the pane's thinking line.
        "state": Field { $0.state = "done" },
        "lifecycle": Field { $0.lifecycle = "stopped" },
        "lastKind": Field { $0.lastKind = "permission_prompt" },
        // The compaction overlay on the ring.
        "compacting": Field { $0.compacting = TrackerCompacting(since: epoch, trigger: "auto") },
        // The health bar's pips, and the age clock.
        "healthScore": Field { $0.healthScore = 0.9 },
        "createdAt": Field { $0.createdAt = epoch.addingTimeInterval(-60) },
        // The TUI badge on a worker's plate.
        "mode": Field { $0.mode = "tui" },
        // The group's colour is the master's own, else its project's.
        "displayColor": Field { $0.displayColor = "magenta" },
        "repoColor": Field { $0.repoColor = "orange" },
        // The turn's time while working, from the first of these the clock has (`TurnClock`).
        "elapsedSince": Field { $0.elapsedSince = epoch },
        "elapsedSeedMS": Field { $0.elapsedSeedMS = 5000 },
        "duration": Field { $0.duration = "0:00:09" },
        // Drawn through other fields of the row: the model pill, the message and its style.
        "model": Field { $0.model = "claude-opus-5-5" },
        "reasoningEffort": Field { $0.reasoningEffort = "high" },
        "requestedModel": Field { $0.requestedModel = "claude-opus-5-5" },
        "requestedReasoningEffort": Field { $0.requestedReasoningEffort = "high" },
        "narration": Field { $0.narration = "A new line." },
        "lastMessage": Field { $0.lastMessage = TrackerMessage(text: "Said it.", at: epoch) },
    ]

    /// What no view of the page draws from a row. A push that changes only these leaves the page equal.
    private static let undrawn: [String: Field] = [
        // The daemon's counts of a master's pull requests: the row draws a line (or a chip) for each pull request its session owns, not the counts.
        "pullRequestCounts": Field { $0.pullRequestCounts = PullRequestCounts(open: 3) },
        // The project filter reads it from the rows the store was given, before the page is built.
        "repoIdentity": Field { $0.repoIdentity = "/p/other" },
        "repoName": Field { $0.repoName = "Other" },
        "repoPath": Field { $0.repoPath = "/tmp/other" },
        "worktreePath": Field { $0.worktreePath = "/tmp/other" },
        "snippet": Field { $0.snippet = "Running tests" },
        // Which master a worker stands under is the page's own grouping.
        "parentID": Field { $0.parentID = "elsewhere" },
        "workerCount": Field { $0.workerCount = 7 },
        "pullRequestsRev": Field { $0.pullRequestsRev = "r9" },
        "piProgress": Field { $0.piProgress = "Reading the code" },
        // The activity the tracker's own plate shows; the page draws none of it.
        "cast": Field { $0.cast = TrackerCast(tool: "Bash", startedAt: epoch, typicalMS: 1000) },
        "lastExchange": Field { $0.lastExchange = TrackerExchange(kind: "report", at: epoch) },
        // The store reads the latest of these (`DashboardStore.session(for:)`); the pane compares its own body, which holds the message's time. A master's row draws that time beside its text (`messageTime`; `aMastersMessageTimeIsDrawn`).
        "lastChatAt": Field { $0.lastChatAt = epoch.addingTimeInterval(30) },
        "conversationAt": Field { $0.conversationAt = epoch.addingTimeInterval(30) },
        "activeSubagents": Field { $0.activeSubagents = 2 },
        "healthScoreReason": Field { $0.healthScoreReason = "context 180K of 250K" },
    ]

    private struct Field {
        let change: (inout TrackerSession) -> Void
        init(_ change: @escaping (inout TrackerSession) -> Void) {
            self.change = change
        }
    }

    private static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    private static func everyFieldOfASessionIsListedAsDrawnOrNot() {
        let fields = Set(Mirror(reflecting: master()).children.compactMap(\.label))
        let listed = Set(drawn.keys).union(undrawn.keys)
        expect(fields.subtracting(listed).isEmpty, "a field of a tracker row is not listed as drawn or not: \(fields.subtracting(listed).sorted()). Decide whether a view of the page reads it, and list it here and in DashboardRow.Drawn.")
        expect(listed.subtracting(fields).isEmpty, "a listed field is not a field of a tracker row: \(listed.subtracting(fields).sorted())")
        expect(Set(drawn.keys).isDisjoint(with: undrawn.keys), "a field is listed as both drawn and not")
    }

    /// A master's time stands at the left of its text: the message's own, else the narration's last chat time. It is drawn only with text beside it.
    private static func aMastersMessageTimeIsDrawn() {
        var said = master()
        said.lastMessage = TrackerMessage(text: "Said it.", at: epoch)
        var later = said
        later.lastMessage = TrackerMessage(text: "Said it.", at: epoch.addingTimeInterval(120))
        expect(page(later, worker()) != page(said, worker()), "a message's own time is drawn beside it")
        var narrating = master()
        narrating.narration = "Reading."
        var narratedLater = narrating
        narratedLater.lastChatAt = epoch.addingTimeInterval(120)
        expect(page(narratedLater, worker()) != page(narrating, worker()), "with no message the narration's time, the last chat time, is drawn beside it")
        var quiet = master()
        quiet.lastChatAt = epoch
        expect(page(quiet, worker()) == page(master(), worker()), "a master with no text draws no time, so its chat time moves nothing")
    }

    private static func aDrawnFieldChangesTheRowAndAnUndrawnOneDoesNot() {
        let base = page(master(), worker())
        for (name, field) in drawn {
            var changed = master()
            field.change(&changed)
            expect(page(changed, worker()) != base, "changing \(name) should change the page: it is drawn")
        }
        for (name, field) in undrawn {
            var changed = master()
            field.change(&changed)
            expect(page(changed, worker()) == base, "changing \(name) should leave the page equal: it is not drawn")
            var changedWorker = worker()
            field.change(&changedWorker)
            if name != "parentID" {
                expect(page(master(), changedWorker) == base, "changing a worker's \(name) should leave the page equal: it is not drawn")
            }
        }
    }

    /// The turn's time is shown while the session is mid-turn (working, blocked or needing input), from the first source the clock has, and is not shown otherwise.
    private static func theTurnsTimeIsDrawnFromTheSourceTheClockReads() {
        var since = master()
        since.elapsedSince = epoch
        since.elapsedSeedMS = 1000
        let base = page(since, worker())
        var seed = since
        seed.elapsedSeedMS = 9000
        expect(page(seed, worker()) == base, "the seed is not read while the turn counts from an instant")
        var duration = since
        duration.duration = "9:09:09"
        expect(page(duration, worker()) == base, "nor is the duration text")
        var later = since
        later.elapsedSince = epoch.addingTimeInterval(5)
        expect(page(later, worker()) != base, "a new start is drawn")

        var idle = since
        idle.state = "idle"
        var idleLater = idle
        idleLater.elapsedSince = epoch.addingTimeInterval(5)
        idleLater.elapsedSeedMS = 7
        idleLater.duration = "1:00:00"
        expect(page(idle, worker()) == page(idleLater, worker()), "a session that is not mid-turn shows no time, whatever its clock says")
        var blocked = since
        blocked.state = "blocked"
        var blockedLater = blocked
        blockedLater.elapsedSince = epoch.addingTimeInterval(5)
        expect(page(blocked, worker()) != page(blockedLater, worker()), "a blocked session is mid-turn: its turn's time is drawn too")
    }

    /// `DashboardRow`'s own fields: each is compared, and `session` is compared through `Drawn`.
    private static func everyFieldOfARowIsComparedOrIsTheSession() {
        let source = master()
        let row = page(source, worker()).groups[0].master
        let fields = Set(Mirror(reflecting: row).children.compactMap(\.label))
        let compared: Set<String> = ["kind", "lines", "message", "messageIsFinal", "messageTime", "runtime", "pullRequests", "status", "isCompacting", "groupColor", "artifacts"]
        expect(fields.subtracting(compared).subtracting(["session"]).isEmpty, "a field of DashboardRow is neither compared nor the session: \(fields.subtracting(compared).subtracting(["session"]).sorted()). Compare it in DashboardRow.==.")
        let base = row
        func changed(_ build: (DashboardRow) -> DashboardRow) -> Bool { build(base) != base }
        expect(changed { DashboardRow(session: source, kind: .worker, lines: $0.lines, message: $0.message, messageIsFinal: $0.messageIsFinal, runtime: $0.runtime, pullRequests: $0.pullRequests, groupColor: $0.groupColor) }, "the kind is compared")
        expect(changed { DashboardRow(session: source, kind: $0.kind, message: "x", runtime: $0.runtime, pullRequests: $0.pullRequests, groupColor: $0.groupColor) }, "the message is compared")
        expect(changed { DashboardRow(session: source, kind: $0.kind, message: $0.message, messageIsFinal: true, runtime: $0.runtime, pullRequests: $0.pullRequests, groupColor: $0.groupColor) }, "its style is compared")
        expect(changed { DashboardRow(session: source, kind: $0.kind, message: $0.message, messageTime: "10:02", runtime: $0.runtime, pullRequests: $0.pullRequests, groupColor: $0.groupColor) }, "its time is compared")
        expect(changed { DashboardRow(session: source, kind: $0.kind, message: $0.message, runtime: ["m"], pullRequests: $0.pullRequests, groupColor: $0.groupColor) }, "the runtime is compared")
        expect(changed { DashboardRow(session: source, kind: $0.kind, message: $0.message, runtime: $0.runtime, pullRequests: $0.pullRequests, groupColor: DashboardGroupColor(sessionColor: "green")) }, "the group colour is compared")
    }

    // MARK: - The store

    private final class Notified: @unchecked Sendable {
        var page = false
        var pane = false
    }

    private static func watch(_ store: DashboardStore) -> Notified {
        let notified = Notified()
        withObservationTracking({ _ = store.page }, onChange: { notified.page = true })
        withObservationTracking({ _ = store.pane }, onChange: { notified.pane = true })
        return notified
    }

    private static func aPushThatChangesNothingDrawnLeavesThePageAndThePaneAlone() {
        let store = DashboardStore(calendar: tokyo, schedule: { _ in })
        let sessions = [master(), worker()]
        _ = store.sync(repos: repos(sessions), isVisible: true)
        expect(store.pane?.row.id == "m", "the pane is on the first master")
        let paneBefore = store.pane
        let notified = watch(store)
        var pushed = sessions
        for index in pushed.indices {
            pushed[index].cast = TrackerCast(tool: "Bash", startedAt: epoch, typicalMS: 900)
            pushed[index].snippet = "Running tests"
            // Only a working session shows its turn's time: the idle worker's clock is not drawn.
            if pushed[index].state != "working" {
                pushed[index].elapsedSeedMS = 4242
            }
            pushed[index].lastChatAt = epoch
            pushed[index].workerCount = 3
            pushed[index].activeSubagents = 1
        }
        _ = store.sync(repos: repos(pushed), isVisible: true)
        expect(!notified.page, "the page does not notify when only undrawn fields changed")
        expect(!notified.pane, "nor does the pane")
        expect(store.pane == paneBefore, "and the pane is the one it was")
    }

    private static func aDrawnChangeReachesThePageAndThePane() {
        let store = DashboardStore(calendar: tokyo, schedule: { _ in })
        let sessions = [master(), worker()]
        _ = store.sync(repos: repos(sessions), isVisible: true)
        let notified = watch(store)
        var pushed = sessions
        pushed[0].title = "Renamed master"
        _ = store.sync(repos: repos(pushed), isVisible: true)
        expect(notified.page && notified.pane, "a drawn change notifies the page and the pane of that row")
        expect(store.page.groups[0].master.drawn.title == "Renamed master" && store.pane?.row.drawn.title == "Renamed master", "and shows it")

        let workerNotified = watch(store)
        pushed[1].healthScore = 0.2
        _ = store.sync(repos: repos(pushed), isVisible: true)
        expect(workerNotified.page, "a worker's drawn change notifies the page")
        expect(!workerNotified.pane, "but not the pane of the master the cursor is on")
    }

    /// The page may hold an older tracker row, in fields it does not draw; what asks the daemon for something reads the latest.
    private static func theReadsFollowTheLatestRowNotTheOneTheRowHolds() {
        let store = DashboardStore(calendar: tokyo, schedule: { _ in })
        var asked: [ConversationRequest] = []
        store.onConversationRequest = { asked.append($0) }
        var first = master()
        first.conversationAt = epoch
        _ = store.sync(repos: repos([first, worker()]), isVisible: true)
        expect(asked.count == 1, "the page opening asks for the selected master's conversation, got \(asked.count)")
        let request = asked[0]
        store.receive(ConversationPayload(sessionID: "m", entries: []), for: request)
        var next = first
        next.conversationAt = epoch.addingTimeInterval(10)
        _ = store.sync(repos: repos([next, worker()]), isVisible: true)
        expect(asked.count == 2, "a new change signal on the row asks again although the page drew nothing new, got \(asked.count)")
        expect(store.session(for: "m")?.conversationAt == next.conversationAt, "the latest row is there to read")
    }

    private static func thePaneIsMadeAgainWhenItsInputsChange() {
        let store = DashboardStore(calendar: tokyo, schedule: { _ in })
        var asked: [ConversationRequest] = []
        store.onConversationRequest = { asked.append($0) }
        var first = master()
        first.conversationAt = epoch
        _ = store.sync(repos: repos([first, worker()]), isVisible: true)
        var notified = watch(store)
        store.navigator.select("w1")
        expect(notified.pane && store.pane?.row.id == "w1", "a cursor move makes the pane again")

        store.navigator.select("m")
        guard let request = asked.first else {
            expect(false, "the master's conversation was asked for")
            return
        }
        let entry = ConversationEntry(role: .user, text: "hello", at: epoch)
        notified = watch(store)
        store.receive(ConversationPayload(sessionID: "m", entries: [entry]), for: request)
        expect(notified.pane, "a conversation that lands makes the pane again")
        expect(store.pane?.showsChat == true, "and shows the chat")

        notified = watch(store)
        store.receive(ConversationPayload(sessionID: "m", entries: [entry]), for: request)
        expect(!notified.pane, "a reply with the content already held does not notify")

        notified = watch(store)
        store.compose.setDraft("next", for: "m")
        store.send()
        expect(notified.pane, "a send's pending bubble makes it again")
        expect(store.pane?.body.chatItemCount == 3, "with the bubble and the working master's live line in the chat")
    }

    private static func theSummaryCountsTheRowsStatuses() {
        var done = worker()
        done.state = "done"
        let rows = page(master(), done)
        expect(rows.summary.entries.map(\.kind) == [.working, .done], "the summary counts each row's status, got \(rows.summary.entries.map(\.kind))")
        expect(rows.summary == DashboardSummary.make(sessions: [master(), done]), "as it counted the sessions' own")
    }

    // MARK: - Fixtures

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private static func master() -> TrackerSession {
        TrackerSession(
            id: "m", title: "Master", repoIdentity: "/p/a", repoName: "A", repoColor: "green", sessionClass: "wizard", agent: "claude",
            role: "master", state: "working", lastMessage: nil, healthScore: 0.5
        )
    }

    private static func worker() -> TrackerSession {
        TrackerSession(id: "w1", title: "Worker", repoName: "A", sessionClass: "wizard", agent: "codex", role: "worker", state: "idle", parentID: "m")
    }

    private static func repos(_ sessions: [TrackerSession]) -> [TrackerRepo] {
        [TrackerRepo(id: "a", name: "A", color: "green", sessions: sessions)]
    }

    private static func page(_ master: TrackerSession, _ worker: TrackerSession) -> DashboardPage {
        DashboardModel.build(repos: repos([master, worker]), pullRequests: [], workerLines: [:], calendar: tokyo)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardRowDrawnTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}

private extension DashboardPaneBody {
    var chatItemCount: Int? {
        if case .conversation(let chat) = self {
            return chat.items.count
        }
        return nil
    }
}
