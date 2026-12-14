import Foundation
import QuestmasterCore

/// The detail pane's Artifacts section (which artifacts, newest first, the cap, the count, the project name and the day).
struct DashboardPaneArtifactsTests {
    static func run() {
        theNewestFiveShowAndTheCountIsTheTotal()
        anArtifactOfTwoSessionsCountsOnce()
        theDayIsTheDocksOwnAndAnUnreadableTimeSortsLast()
        aLongListSortsByTheInstantNotTheText()
        theProjectIsNamedByItsIdElseTheGroups()
        theProjectColorIsTheListedProjectsElseEmpty()
        aMastersPaneListsItsGroupAndAWorkersItsOwn()
        theSectionFollowsTheSnapshot()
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

    private static func aLongListSortsByTheInstantNotTheText() {
        // Mixed zones and fractions: the text order and the time order differ (a +09:00 stamp reads later than the same instant in UTC). The expected order is by the real instant, the stamp.
        var artifacts: [ArtifactReference] = []
        var expectedNewestFirst: [(id: String, stamp: Int)] = []
        for index in 0..<200 {
            let seconds = (index * 37) % 200
            let zoneHours = index % 2 == 0 ? 0 : 9
            let stamp = 1_800_000_000 + seconds * 60 - zoneHours * 3600
            let date = Date(timeIntervalSince1970: TimeInterval(stamp))
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: zoneHours * 3600)
            formatter.formatOptions = index % 3 == 0 ? [.withInternetDateTime, .withFractionalSeconds, .withTimeZone] : [.withInternetDateTime, .withTimeZone]
            artifacts.append(artifact("a\(index)", at: formatter.string(from: date)))
            expectedNewestFirst.append((id: "a\(index)", stamp: stamp))
        }
        let result = DashboardPaneArtifacts.make(sessions: [session("m", artifacts: artifacts)], projectNames: [:], fallbackProjectName: "A")
        let expected = expectedNewestFirst.sorted { $0.stamp > $1.stamp }.prefix(DashboardPaneArtifacts.rowLimit).map(\.id)
        expect(result.total == 200, "all two hundred count, got \(result.total)")
        expect(result.rows.map(\.id) == expected, "the newest by instant across zones and fractions, got \(result.rows.map(\.id)) want \(expected)")
    }

    private static func theProjectIsNamedByItsIdElseTheGroups() {
        let result = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [artifact("a", at: "2026-04-02T10:00:00Z", project: "/p/other"), artifact("b", at: "2026-04-01T10:00:00Z", project: "/p/gone")])],
            projectNames: ["/p/other": "Other"], fallbackProjectName: "Group"
        )
        expect(result.rows.map(\.projectName) == ["Other", "Group"], "a known project by its name, an unknown one by the group's, got \(result.rows.map(\.projectName))")
    }

    private static func theProjectColorIsTheListedProjectsElseEmpty() {
        let result = DashboardPaneArtifacts.make(
            sessions: [session("m", artifacts: [artifact("a", at: "2026-04-02T10:00:00Z", project: "/p/other"), artifact("b", at: "2026-04-01T10:00:00Z", project: "/p/gone")])],
            projectNames: ["/p/other": "Other"], projectColors: ["/p/other": "teal"], fallbackProjectName: "Group"
        )
        expect(result.rows.map(\.projectColor) == ["teal", ""], "a known project by its colour, an unknown one by none, got \(result.rows.map(\.projectColor))")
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
        expect(store.pane?.artifacts.rows.first?.projectColor == "green", "coloured by the listed project")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardPaneArtifactsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
