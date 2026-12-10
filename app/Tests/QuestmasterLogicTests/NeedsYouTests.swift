import Foundation
import Observation
import QuestmasterCore

struct NeedsYouTests {
    static func run() {
        aBlockedMasterIsListedWithWhenItBlocked()
        workersAndStoppedMastersAreLeftOut()
        lowHealthIsTheLastTwoPips()
        noHealthDataIsNotLow()
        aBlockedAndLowMasterIsOneItemWithBothReasons()
        itemsOrderBlockedFirstThenLongestWaiting()
        lowHealthOrdersByLeastLeftAndTiesBreakById()
        theStoreDerivesItsListAndPublishesOnlyChanges()
        print("NeedsYouTests: all tests passed")
    }

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func session(
        _ id: String, role: String = "master", state: String = "idle", lifecycle: String = "active",
        score: Double? = nil, since: Date? = nil
    ) -> TrackerSession {
        var session = TrackerSession(
            id: id, title: id, repoName: "A", agent: "claude", role: role, state: state, parentID: role == "worker" ? "m" : "",
            elapsedSince: since, healthScore: score
        )
        session.lifecycle = lifecycle
        return session
    }

    private static func ids(_ items: [NeedsYouItem]) -> [String] { items.map(\.sessionID) }

    private static func aBlockedMasterIsListedWithWhenItBlocked() {
        let items = NeedsYou.items(sessions: [session("m", state: "blocked", since: t0), session("quiet")])
        expect(items == [NeedsYouItem(sessionID: "m", kind: .blocked, since: t0)], "a blocked master is one blocked item with its time, got \(items)")
        expect(NeedsYou.items(sessions: [session("m")]).isEmpty, "an idle healthy master is not listed")
        expect(NeedsYou.items(sessions: [session("m", state: "working", score: 1)]).isEmpty, "a working healthy master is not listed")
    }

    private static func workersAndStoppedMastersAreLeftOut() {
        let sessions = [
            session("w", role: "worker", state: "blocked", since: t0),
            session("wl", role: "worker", score: 0),
            session("sh", role: "shell", state: "blocked"),
            session("dead", state: "blocked", lifecycle: "stopped"),
            session("deadlow", state: "stopped", lifecycle: "stopped", score: 0),
            session("gone", state: "blocked", lifecycle: "exited", score: 0),
        ]
        expect(NeedsYou.items(sessions: sessions).isEmpty, "workers, shells and stopped or exited masters never appear: \(NeedsYou.items(sessions: sessions))")
    }

    private static func lowHealthIsTheLastTwoPips() {
        // Score is health left; "spent" is 1 - score.
        let cases: [(spent: Double, low: Bool)] = [(0.7, false), (0.79, false), (0.795, false), (0.8, true), (0.85, true), (1.0, true)]
        for (spent, low) in cases {
            let score = 1 - spent
            expect(NeedsYou.isLowHealth(score: score) == low, "\(spent) spent is \(low ? "" : "not ")low")
            let items = NeedsYou.items(sessions: [session("m", score: score)])
            expect(items.isEmpty == !low, "\(spent) spent lists \(low ? "an item" : "nothing"), got \(items)")
        }
        // The same pips the plate fills: at most two filled means low.
        for score in stride(from: 0.0, through: 1.0, by: 0.01) {
            expect(NeedsYou.isLowHealth(score: score) == (TrackerHealthPips.filled(score: score) <= 2), "score \(score) follows the plate's pips")
        }
        let items = NeedsYou.items(sessions: [session("m", score: 0.2)])
        expect(items == [NeedsYouItem(sessionID: "m", kind: .lowHealth, since: nil, healthRemaining: 0.2)], "a low master carries what it has left and no time, got \(items)")
        expect(NeedsYou.items(sessions: [session("m", score: -0.5)]).first?.healthRemaining == 0, "an out-of-range score clamps")
        expect(NeedsYou.lowHealthSpent == 0.8, "the threshold is 80% spent")
    }

    private static func noHealthDataIsNotLow() {
        expect(NeedsYou.items(sessions: [session("m", score: nil)]).isEmpty, "a master with no health data is not listed")
        expect(!NeedsYou.isLowHealth(score: .nan), "a non-finite score is not read as low")
    }

    private static func aBlockedAndLowMasterIsOneItemWithBothReasons() {
        let items = NeedsYou.items(sessions: [session("m", state: "blocked", score: 0.1, since: t0)])
        expect(items == [NeedsYouItem(sessionID: "m", kind: .blocked, since: t0, healthRemaining: 0.1)], "one item: blocked, with its time and its health, got \(items)")
        let healthy = NeedsYou.items(sessions: [session("m", state: "blocked", score: 0.9, since: t0)])
        expect(healthy.first?.healthRemaining == nil, "a blocked master with health to spare shows none")
    }

    private static func itemsOrderBlockedFirstThenLongestWaiting() {
        let sessions = [
            session("low", score: 0.05),
            session("b-new", state: "blocked", since: t0.addingTimeInterval(-60)),
            session("b-old", state: "blocked", since: t0.addingTimeInterval(-600)),
            session("b-none", state: "blocked"),
            session("b-tie2", state: "blocked", since: t0.addingTimeInterval(-60)),
            session("b-tie1", state: "blocked", since: t0.addingTimeInterval(-60)),
        ]
        let order = ids(NeedsYou.items(sessions: sessions))
        expect(order == ["b-old", "b-new", "b-tie1", "b-tie2", "b-none", "low"], "blocked first, longest waiting first, ties by id, no time last; got \(order)")
        expect(ids(NeedsYou.items(sessions: sessions.reversed())) == order, "the order does not depend on the input order")
    }

    private static func lowHealthOrdersByLeastLeftAndTiesBreakById() {
        let order = ids(NeedsYou.items(sessions: [session("b", score: 0.1), session("c", score: 0.0), session("a", score: 0.1), session("d", score: 0.2)]))
        expect(order == ["c", "a", "b", "d"], "low health: least left first, ties by id; got \(order)")
    }

    private static func theStoreDerivesItsListAndPublishesOnlyChanges() {
        let store = DashboardStore()
        func repos(_ sessions: [TrackerSession]) -> [TrackerRepo] { [TrackerRepo(id: "r", name: "A", sessions: sessions)] }
        expect(store.needsYou.isEmpty, "nothing listed to start")
        _ = store.sync(repos: repos([session("m", state: "blocked", since: t0)]), isVisible: false)
        expect(ids(store.needsYou) == ["m"], "a hidden page already has its list")
        let changes = ObservationCount()
        withObservationTracking({ _ = store.needsYou }, onChange: { changes.value += 1 })
        _ = store.sync(repos: repos([session("m", state: "blocked", since: t0), session("w", role: "worker", state: "blocked")]), isVisible: true)
        expect(changes.value == 0, "an update that leaves the list alone does not publish it")
        _ = store.sync(repos: repos([session("m", state: "idle")]), isVisible: true)
        expect(changes.value == 1 && store.needsYou.isEmpty, "an item clears itself when its condition does")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("NeedsYouTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
