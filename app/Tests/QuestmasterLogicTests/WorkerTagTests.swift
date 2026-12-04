import Foundation
import Observation
import QuestmasterCore

struct WorkerTagTests {
    private static let now = Date(timeIntervalSince1970: 1_780_000_000)

    static func run() {
        aSelectedTabNamesItsWorker()
        theOnlyWorkerHasATagWithoutATab()
        theAllTabAndAMissingRowHaveNoTag()
        theTagKeepsTheWholeTitle()
        runtimeIsWhatTheHarnessReportedElseWhatWasRequested()
        theTimeIsTheCurrentTurnsAndOnlyWhileWorking()
        theTimeStaysInTheTrackersUnits()
        onlyATUIWorkerCarriesTheBadge()
        theTagTakesItsPortraitFromTheWorkersClass()
        theTagCarriesTheWorkersHealthScore()
        theStoreFollowsTabsAndRows()
        theStoreHasNoTagUnattachedOrWithoutWorkers()
        theTagIsEqualUntilWhatItDrawsChanges()
        aPushThatChangesOnlyUndrawnFieldsDoesNotNotifyTheTag()
        print("WorkerTagTests: all tests passed")
    }

    // MARK: - Which worker

    private static func aSelectedTabNamesItsWorker() {
        let rows = [row("w1", title: "First worker"), row("w2", title: "Second worker")]
        let workers = rows.map { WorkerLogWorker(id: $0.id, name: $0.title) }
        let tag = WorkerTag.resolve(workers: workers, selectedID: "w2", rows: rows)
        expect(tag?.worker.id == "w2" && tag?.title == "Second worker", "a selected tab should name its worker, got \(String(describing: tag?.title))")
        let other = WorkerTag.resolve(workers: workers, selectedID: "w1", rows: rows)
        expect(other?.worker.id == "w1", "another tab should name another worker")
    }

    private static func theOnlyWorkerHasATagWithoutATab() {
        let only = row("w1", title: "Only worker")
        let tag = WorkerTag.resolve(workers: [WorkerLogWorker(id: "w1", name: "Only worker")], selectedID: nil, rows: [only])
        expect(tag?.worker.id == "w1", "a master's only worker has a tag although there is no tab to select")
    }

    private static func theAllTabAndAMissingRowHaveNoTag() {
        let rows = [row("w1", title: "First"), row("w2", title: "Second")]
        let workers = rows.map { WorkerLogWorker(id: $0.id, name: $0.title) }
        expect(WorkerTag.resolve(workers: workers, selectedID: nil, rows: rows) == nil, "the All tab shows no tag")
        expect(WorkerTag.resolve(workers: [], selectedID: nil, rows: []) == nil, "no worker, no tag")
        expect(WorkerTag.resolve(workers: workers, selectedID: "w9", rows: rows) == nil, "a tab that is not a worker names none")
        expect(WorkerTag.resolve(workers: workers, selectedID: "w2", rows: [rows[0]]) == nil, "a worker with no row has no tag")
        expect(WorkerTag.resolve(workers: [workers[0]], selectedID: nil, rows: []) == nil, "the only worker with no row has none either")
    }

    /// The tabs and the log's lines cap a name; the tag has the room, so it names the worker by its whole title.
    private static func theTagKeepsTheWholeTitle() {
        let long = row("w1", title: "  Implement ABC-123 in the billing service  ")
        let tag = WorkerTag.resolve(workers: [WorkerLogWorker(id: "w1", name: "Implement ABC…")], selectedID: nil, rows: [long])
        expect(tag?.title == "Implement ABC-123 in the billing service", "the tag should carry the whole trimmed title, got \(String(describing: tag?.title))")
        let blank = row("w1", title: "   ")
        let fallback = WorkerTag.resolve(workers: [WorkerLogWorker(id: "w1", name: "w1")], selectedID: nil, rows: [blank])
        expect(fallback?.title == "w1", "a blank title falls back to the name the tabs draw, got \(String(describing: fallback?.title))")
    }

    // MARK: - Model and effort

    private static func runtimeIsWhatTheHarnessReportedElseWhatWasRequested() {
        func runtime(_ model: String, _ effort: String, requested requestedModel: String = "", _ requestedEffort: String = "") -> [String] {
            WorkerTag(
                worker: row("w1", model: model, effort: effort, requestedModel: requestedModel, requestedEffort: requestedEffort),
                title: "Worker"
            ).runtime
        }
        expect(runtime("claude-haiku-5-5", "max") == ["claude-haiku-5-5", "max"], "what the harness reported is shown: model, then effort")
        expect(runtime("claude-haiku-5-5", "max", requested: "haiku", "low") == ["claude-haiku-5-5", "max"], "what was reported wins over what was asked for")
        expect(runtime("", "", requested: "sonnet", "high") == ["sonnet", "high"], "a worker that reported nothing shows its request")
        expect(runtime("claude-haiku-5-5", "", requested: "haiku", "high") == ["claude-haiku-5-5", "high"], "each of the two falls back on its own")
        expect(runtime("", "max", requested: "haiku", "") == ["haiku", "max"], "the model falls back while the reported effort stays")
        expect(runtime("", "", requested: "sonnet", "") == ["sonnet"], "a request with no effort shows the model alone")
        expect(runtime("", "", requested: "", "high") == ["high"], "a request with no model shows the effort alone")
        expect(runtime("", "") == [], "a worker with nothing known shows no model line")
        expect(runtime("  ", "\n", requested: " sonnet ", " high ") == ["sonnet", "high"], "blanks count as nothing and the rest is trimmed")
    }

    // MARK: - Turn time

    private static func theTimeIsTheCurrentTurnsAndOnlyWhileWorking() {
        let since = now.addingTimeInterval(-(12 * 60 + 56))
        let working = tag(row("w1", state: "working", since: since))
        expect(working.isWorking && working.turnTime(at: now) == "12m56s", "a working worker shows its turn's time, got \(String(describing: working.turnTime(at: now)))")
        expect(working.turnTime(at: now.addingTimeInterval(4)) == "13m00s", "the time counts from the instant the turn began")
        expect(working.turnTime(at: now.addingTimeInterval(-3_600)) == nil, "a clock behind the turn's start shows no time rather than a negative one")

        let states: [(String, String)] = [
            ("idle", "active"), ("starting", "active"), ("done", "active"), ("blocked", "active"), ("needs-input", "active"),
            ("error", "active"), ("working", "stopped"), ("stopped", "stopped"), ("exited", "exited"),
        ]
        for (state, lifecycle) in states {
            let other = tag(row("w1", state: state, lifecycle: lifecycle, since: since))
            expect(!other.isWorking && other.turnTime(at: now) == nil, "a \(state) worker (\(lifecycle)) shows no time, got \(String(describing: other.turnTime(at: now)))")
        }
        let unknown = tag(row("w1", state: "working"))
        expect(unknown.isWorking && unknown.turnTime(at: now) == nil, "a working worker with no start instant has no time to show")
        let seeded = tag(row("w1", state: "working", seedMS: 125_000))
        expect(seeded.turnTime(at: now) == "02m05s", "a time that does not count from an instant is the seeded one, got \(String(describing: seeded.turnTime(at: now)))")
    }

    /// The plates' own units: minutes and seconds under an hour, hours and minutes from one.
    private static func theTimeStaysInTheTrackersUnits() {
        let cases: [(TimeInterval, String)] = [(1, "00m01s"), (59, "00m59s"), (600, "10m00s"), (3_599, "59m59s"), (3_600, "01h00m"), (5_400, "01h30m"), (36_000 + 120, "10h02m")]
        for (seconds, expected) in cases {
            let shown = tag(row("w1", state: "working", since: now.addingTimeInterval(-seconds))).turnTime(at: now)
            expect(shown == expected, "\(Int(seconds)) s should read \(expected), got \(String(describing: shown))")
            expect(shown?.count == 6, "the time is always six characters, so its column never moves: \(String(describing: shown))")
        }
    }

    /// The badge follows the row's mode, whatever the worker is doing: a headless row, a row that reports no mode and an
    /// unknown mode show none, and a TUI worker keeps it while idle, stopped or working.
    private static func onlyATUIWorkerCarriesTheBadge() {
        expect(tag(row("w1", mode: "tui")).runsAsTUI, "a TUI row should carry the badge")
        for mode in ["headless", "", "future"] {
            expect(!tag(row("w1", mode: mode)).runsAsTUI, "a row in mode \"\(mode)\" should not carry the badge")
        }
        for state in ["idle", "working", "stopped"] {
            expect(tag(row("w1", state: state, mode: "tui")).runsAsTUI, "a \(state) TUI worker should keep the badge")
        }
    }

    private static func theTagTakesItsPortraitFromTheWorkersClass() {
        expect(tag(row("w1", sessionClass: "wizard")).portrait == .familiar(.wizard), "a worker of a wizard's company shows the wizard's familiar")
        expect(tag(row("w1", sessionClass: "")).portrait == nil, "a worker with no known class has no portrait, so the tag draws its agent's logo")
    }

    // MARK: - The store

    private static func theStoreFollowsTabsAndRows() {
        let store = WorkerChatStore()
        let first = row("w1", title: "First worker", state: "working", since: now.addingTimeInterval(-60))
        let second = row("w2", title: "Second worker", state: "idle", model: "claude-haiku-5-5", effort: "max")
        _ = store.sync(selectedSessionID: "m", sessions: [master] + [first, second], isVisible: true)
        expect(store.tag == nil, "the All tab shows no tag")

        store.selectWorker("w2")
        expect(store.tag?.worker.id == "w2" && store.tag?.runtime == ["claude-haiku-5-5", "max"], "selecting a tab shows that worker's tag")
        store.selectWorker("w1")
        expect(store.tag?.worker.id == "w1" && store.tag?.isWorking == true, "another tab shows its own")

        var working = first
        working.state = "idle"
        working.model = "claude-sonnet-5-5"
        _ = store.sync(selectedSessionID: "m", sessions: [master, working, second], isVisible: true)
        expect(store.tag?.worker.id == "w1" && store.tag?.isWorking == false && store.tag?.runtime.first == "claude-sonnet-5-5", "a row update reaches the tag of the selected tab")

        store.selectWorker(nil)
        expect(store.tag == nil, "back on All, the tag goes")
        store.selectWorker("w2")
        _ = store.sync(selectedSessionID: "m", sessions: [master, working, row("w3", title: "Third worker")], isVisible: true)
        expect(store.tag == nil, "a worker that left takes its tag with it as the tab falls back to All")
        _ = store.sync(selectedSessionID: "m", sessions: [master, working], isVisible: true)
        expect(store.tag?.worker.id == "w1", "with one worker left the tabs go and the tag names the worker that remains")
    }

    private static func theStoreHasNoTagUnattachedOrWithoutWorkers() {
        let store = WorkerChatStore()
        _ = store.sync(selectedSessionID: "m", sessions: [master, row("w1", title: "Only worker")], isVisible: true)
        expect(store.tag?.worker.id == "w1" && !store.showsTabs, "a master's only worker has a tag and no tabs")
        _ = store.sync(selectedSessionID: "m", sessions: [master, row("w1", title: "Only worker"), row("w2", title: "Second")], isVisible: true)
        expect(store.tag == nil && store.showsTabs, "a second worker brings the tabs and the All tab, which has no tag")
        _ = store.sync(selectedSessionID: "m", sessions: [master], isVisible: true)
        expect(store.tag == nil, "a master with no workers has no tag")
        _ = store.sync(selectedSessionID: "m", sessions: [master, row("w1", title: "Only worker")], isVisible: true)
        expect(store.tag != nil, "the tag returns with the worker")
        _ = store.sync(selectedSessionID: nil, sessions: [master, row("w1", title: "Only worker")], isVisible: true)
        expect(store.tag == nil, "nothing attached, nothing to tag")
    }

    // MARK: - Equality

    /// Equal tags draw the same, and a tag differs as soon as one drawn field differs. A snippet, a repo path, or an
    /// elapsed text that a known turn start makes unread, leaves the tag equal.
    /// The pips under the title follow the worker's health score: a row with none has none, and a new score is a change the tag draws.
    private static func theTagCarriesTheWorkersHealthScore() {
        let base = row("w1", state: "working", since: now)
        expect(tag(base).healthScore == nil, "a worker with no health score has none on its tag")
        var scored = base
        scored.healthScore = 0.62
        expect(tag(scored).healthScore == 0.62, "the tag carries the worker's score")
        expect(tag(base) != tag(scored), "a new score should make the tag differ, so its pips redraw")
        var other = scored
        other.healthScore = 0.2
        expect(tag(scored) != tag(other), "a changed score should make the tag differ")
        var reason = scored
        reason.healthScoreReason = "context is filling"
        expect(tag(scored) == tag(reason), "a reason the tag does not draw leaves it equal")
    }

    private static func theTagIsEqualUntilWhatItDrawsChanges() {
        let base = row("w1", title: "Worker", state: "working", since: now, model: "claude-haiku-5-5", effort: "max", mode: "headless")
        let tag = WorkerTag(worker: base, title: "Worker")
        var unseen = base
        unseen.snippet = "A line the tag never draws"
        unseen.repoPath = "/elsewhere"
        unseen.duration = "9h"
        expect(tag == WorkerTag(worker: unseen, title: "Worker"), "a change to fields the tag does not draw should leave it equal")
        expect(tag != WorkerTag(worker: base, title: "Renamed"), "a new title should make the tag differ")
        func differs(_ changed: TrackerSession, _ what: String) {
            expect(tag != WorkerTag(worker: changed, title: "Worker"), "a change to \(what) should make the tag differ")
        }
        var other = base
        other.id = "w2"
        differs(other, "the worker")
        var blocked = base
        blocked.state = "blocked"
        differs(blocked, "the status")
        var agent = base
        agent.agent = "codex"
        differs(agent, "the agent")
        var druid = base
        druid.sessionClass = "druid"
        differs(druid, "the class")
        var model = base
        model.model = "other-model"
        differs(model, "the model")
        var tui = base
        tui.mode = "tui"
        differs(tui, "the TUI badge")
        var started = base
        started.elapsedSince = now.addingTimeInterval(-60)
        differs(started, "the turn start")
        var idle = row("w3", state: "working")
        idle.duration = "1m"
        var later = idle
        later.duration = "2m"
        expect(WorkerTag(worker: idle, title: "Worker") != WorkerTag(worker: later, title: "Worker"), "with no turn start, a new elapsed text should make the tag differ")
    }

    /// A flag an observation callback can set. The callback is @Sendable, so it cannot mutate a captured local.
    private final class Notified: @unchecked Sendable {
        var raised = false
    }

    /// The store replaces the tag only when it would draw something else. A push that changes only fields the tag does
    /// not draw notifies nothing observing the tag, and a push that changes a drawn field does.
    private static func aPushThatChangesOnlyUndrawnFieldsDoesNotNotifyTheTag() {
        let store = WorkerChatStore()
        let first = row("w1", title: "Only worker", state: "working", since: now)
        _ = store.sync(selectedSessionID: "m", sessions: [master, first], isVisible: true)
        expect(store.tag?.worker.id == "w1", "the tag should be set before the push")
        let notified = Notified()
        withObservationTracking {
            _ = store.tag
        } onChange: {
            notified.raised = true
        }
        var snippet = first
        snippet.snippet = "The next line of activity"
        _ = store.sync(selectedSessionID: "m", sessions: [master, snippet], isVisible: true)
        expect(!notified.raised, "a push that changes only the snippet should not notify the tag's observers")
        var retitled = first
        retitled.title = "Renamed worker"
        _ = store.sync(selectedSessionID: "m", sessions: [master, retitled], isVisible: true)
        expect(notified.raised, "a push that changes the title should notify the tag's observers")
        expect(store.tag?.title == "Renamed worker", "the tag should show the new title")
    }

    // MARK: - Fixtures

    private static var master: TrackerSession {
        TrackerSession(id: "m", title: "Master", repoName: "Repo", sessionClass: "wizard", agent: "claude", role: "master")
    }

    private static func tag(_ row: TrackerSession) -> WorkerTag {
        WorkerTag(worker: row, title: row.title)
    }

    private static func row(
        _ id: String,
        title: String = "Worker",
        state: String = "idle",
        lifecycle: String = "active",
        sessionClass: String = "wizard",
        since: Date? = nil,
        seedMS: Int? = nil,
        model: String = "",
        effort: String = "",
        requestedModel: String = "",
        requestedEffort: String = "",
        mode: String = ""
    ) -> TrackerSession {
        TrackerSession(
            id: id, title: title, repoName: "Repo", sessionClass: sessionClass, agent: "claude", role: "worker", state: state,
            lifecycle: lifecycle, parentID: "m", elapsedSince: since, elapsedSeedMS: seedMS, mode: mode, model: model, reasoningEffort: effort,
            requestedModel: requestedModel, requestedReasoningEffort: requestedEffort
        )
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("WorkerTagTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
