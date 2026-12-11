import Foundation
import QuestmasterCore

/// The detail pane's Artifacts section (which artifacts, newest first, the cap, the count, the project name and the day) and the rule for which of
/// the Log's entries the figure sets in.
struct DashboardPaneArtifactsTests {
    static func run() {
        theNewestFiveShowAndTheCountIsTheTotal()
        anArtifactOfTwoSessionsCountsOnce()
        theDayIsTheDocksOwnAndAnUnreadableTimeSortsLast()
        theProjectIsNamedByItsIdElseTheGroups()
        aMastersPaneListsItsGroupAndAWorkersItsOwn()
        theSectionFollowsTheSnapshot()
        theFigureSetsInTheEntriesLevelWithIt()
        theFigureSetsInNothingWithoutArt()
    }

    private static func artifact(_ id: String, at time: String, project: String = "/p/a", sessions: [String] = ["m"]) -> ArtifactReference {
        ArtifactReference(
            kind: "html", path: "/tmp/\(id).html", label: "Title \(id)", sessionID: sessions.first ?? "", projectID: project, addedAt: time,
            id: id, sessionIDs: sessions
        )
    }

    private static func session(_ id: String, role: String = "master", parent: String = "", artifacts: [ArtifactReference] = []) -> TrackerSession {
        TrackerSession(id: id, title: id, repoIdentity: "/p/a", repoName: "A", agent: "claude", role: role, state: "idle", parentID: parent, artifacts: artifacts)
    }

    private static func theNewestFiveShowAndTheCountIsTheTotal() {
        let many = (1...8).map { artifact("a\($0)", at: "2026-04-0\($0)T10:00:00Z") }
        let result = DashboardPaneArtifacts.make(sessions: [session("m", artifacts: many)], projectNames: [:], fallbackProjectName: "A")
        expect(result.total == 8, "the header counts them all, got \(result.total)")
        expect(result.rows.map(\.id) == ["a8", "a7", "a6", "a5", "a4"], "the newest five, newest first, got \(result.rows.map(\.id))")
        expect(DashboardPaneArtifacts.rowLimit == 5, "at most five rows")
        expect(DashboardPaneArtifacts.make(sessions: [session("m")], projectNames: [:], fallbackProjectName: "A").isEmpty, "none makes no section")
    }

    private static func anArtifactOfTwoSessionsCountsOnce() {
        let shared = artifact("shared", at: "2026-04-02T10:00:00Z", sessions: ["m", "w"])
        let result = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [shared]), session("w", role: "worker", parent: "m", artifacts: [shared, artifact("own", at: "2026-04-01T10:00:00Z", sessions: ["w"])])],
            projectNames: [:], fallbackProjectName: "A"
        )
        expect(result.total == 2 && result.rows.map(\.id) == ["shared", "own"], "one artifact registered to both is listed once, got \(result.rows.map(\.id))")
    }

    private static func theDayIsTheDocksOwnAndAnUnreadableTimeSortsLast() {
        let result = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [
                artifact("broken", at: "soon"),
                artifact("old", at: "2026-01-02T23:59:59.5Z"),
                artifact("new", at: "2026-12-11T00:00:00+09:00"),
            ])],
            projectNames: [:], fallbackProjectName: "A"
        )
        expect(result.rows.map(\.id) == ["new", "old", "broken"], "an unreadable time goes last, got \(result.rows.map(\.id))")
        expect(result.rows.map(\.date) == ["2026-12-11", "2026-01-02", ""], "the day is the first ten characters, empty when none, got \(result.rows.map(\.date))")
        let ties = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [artifact("x", at: "2026-04-01T10:00:00Z"), artifact("y", at: "2026-04-01T10:00:00Z")])],
            projectNames: [:], fallbackProjectName: "A"
        )
        expect(ties.rows.map(\.id) == ["x", "y"], "equal times keep the order given")
    }

    private static func theProjectIsNamedByItsIdElseTheGroups() {
        let result = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [artifact("a", at: "2026-04-02T10:00:00Z", project: "/p/other"), artifact("b", at: "2026-04-01T10:00:00Z", project: "/p/gone")])],
            projectNames: ["/p/other": "Other"], fallbackProjectName: "Group"
        )
        expect(result.rows.map(\.projectName) == ["Other", "Group"], "a known project by its name, an unknown one by the group's, got \(result.rows.map(\.projectName))")
    }

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private static func store(_ sessions: [TrackerSession], projects: [TrackerProject] = []) -> DashboardStore {
        let store = DashboardStore(calendar: tokyo, schedule: { _ in })
        _ = store.sync(repos: [TrackerRepo(id: "/p/a", name: "A", sessions: sessions)], projects: projects, isVisible: true)
        return store
    }

    private static func aMastersPaneListsItsGroupAndAWorkersItsOwn() {
        let sessions = [
            session("m", artifacts: [artifact("m1", at: "2026-04-01T10:00:00Z")]),
            session("w1", role: "worker", parent: "m", artifacts: [artifact("w1a", at: "2026-04-03T10:00:00Z", sessions: ["w1"])]),
            session("w2", role: "worker", parent: "m", artifacts: [artifact("w2a", at: "2026-04-02T10:00:00Z", sessions: ["w2"])]),
        ]
        let store = store(sessions)
        expect(store.pane?.artifacts.rows.map(\.id) == ["w1a", "w2a", "m1"], "a master's pane lists its own and its workers', got \(String(describing: store.pane?.artifacts.rows.map(\.id)))")
        store.navigator.select("w2")
        expect(store.pane?.artifacts.rows.map(\.id) == ["w2a"], "a worker's lists its own, got \(String(describing: store.pane?.artifacts.rows.map(\.id)))")
    }

    private static func theSectionFollowsTheSnapshot() {
        let project = TrackerProject(id: "/p/a", name: "Listed Name", color: "green")
        let store = store([session("m")], projects: [project])
        expect(store.pane?.artifacts.isEmpty == true, "a session with none has no section")
        _ = store.sync(
            repos: [TrackerRepo(id: "/p/a", name: "A", sessions: [session("m", artifacts: [artifact("a", at: "2026-04-01T10:00:00Z")])])],
            projects: [project], isVisible: true
        )
        expect(store.pane?.artifacts.rows.map(\.id) == ["a"], "a pushed artifact reaches the pane")
        expect(store.pane?.artifacts.rows.first?.projectName == "Listed Name", "named by the listed project")
    }

    // MARK: - The figure's float

    private static func theFigureSetsInTheEntriesLevelWithIt() {
        // Five entries of 40, 10 apart; the figure is 100 tall. From the bottom: the newest's bottom is 0 up, the next's 50, the third's 100.
        let insets = DashboardLogFloat.insets(count: 5, figureHeight: 100, spacing: 10) { _, _ in 40 }
        expect(insets == [false, false, false, true, true], "the two newest are level with the figure, the entry just above its top is not, got \(insets)")
        // An entry reaching across the figure's top is level with it.
        let tall = DashboardLogFloat.insets(count: 3, figureHeight: 100, spacing: 10) { index, _ in index == 1 ? 200 : 40 }
        expect(tall == [false, true, true], "a tall entry that crosses the figure's top is set in whole, and the one above it is not, got \(tall)")
        // A set-in entry may be taller than at full width, and the rule counts the height it has set in.
        let wrapped = DashboardLogFloat.insets(count: 3, figureHeight: 100, spacing: 10) { _, inset in inset ? 90 : 40 }
        expect(wrapped == [false, false, true], "the heights are the set-in ones (90 and 10 more reach the figure's top), got \(wrapped)")
        expect(DashboardLogFloat.insets(count: 1, figureHeight: 100, spacing: 10) { _, _ in 20 } == [true], "a lone short entry is level with it")
        expect(DashboardLogFloat.insets(count: 0, figureHeight: 100, spacing: 10) { _, _ in 20 }.isEmpty, "no entries, none set in")
    }

    private static func theFigureSetsInNothingWithoutArt() {
        let insets = DashboardLogFloat.insets(count: 3, figureHeight: 0, spacing: 10) { _, _ in 40 }
        expect(insets == [false, false, false], "with no figure every entry runs the whole width, got \(insets)")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardPaneArtifactsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
