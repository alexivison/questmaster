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
        aParagraphAcrossTheFiguresTopStraddlesIt()
        theLinesLevelWithTheFigureAreCounted()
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

    private static func fits(
        count: Int, figureHeight: Double, gap: Double = 10, split: Set<Int> = [], height: @escaping (Int, DashboardLogFloat.Fit) -> Double
    ) -> [DashboardLogFloat.Fit] {
        DashboardLogFloat.fits(count: count, figureHeight: figureHeight, gapBefore: { _ in gap }, canSplit: { split.contains($0) }, height: height)
    }

    private static func theFigureSetsInTheEntriesLevelWithIt() {
        // Five segments of 40, 10 apart; the figure is 100 tall. From the bottom: the newest's bottom is 0 up, the next's 50, the third's 100.
        let five = fits(count: 5, figureHeight: 100) { _, _ in 40 }
        expect(five == [.full, .full, .full, .narrow, .narrow], "the two newest are level with the figure, the segment just above its top is not, got \(five)")
        // A tall block that crosses the figure's top is set in whole when it cannot split, and the one above it is not.
        let tall = fits(count: 3, figureHeight: 100) { index, _ in index == 1 ? 200 : 40 }
        expect(tall == [.full, .narrow, .narrow], "a tall block across the figure's top is set in whole, got \(tall)")
        // A set-in segment may be taller than at full width, and the rule counts the height it has set in.
        let wrapped = fits(count: 3, figureHeight: 100) { _, fit in fit == .full ? 40 : 90 }
        expect(wrapped == [.full, .full, .narrow], "the heights are the set-in ones (90 and 10 more reach the figure's top), got \(wrapped)")
        expect(fits(count: 1, figureHeight: 100) { _, _ in 20 } == [.narrow], "a lone short segment is level with it")
        expect(fits(count: 0, figureHeight: 100) { _, _ in 20 }.isEmpty, "no segments, none set in")
        // The gap above a segment is the one the rule adds on the way up: 40 and 70 do not reach 150, 40 + 70 + 40 + 70 does.
        let gapped = fits(count: 4, figureHeight: 150, gap: 70) { _, _ in 40 }
        expect(gapped == [.full, .full, .narrow, .narrow], "the gaps count, got \(gapped)")
    }

    private static func aParagraphAcrossTheFiguresTopStraddlesIt() {
        // The newest segment is 40 tall with 10 under the figure's top... a paragraph of 120 whose bottom stands 40 + 10 up reaches across it.
        let straddled = fits(count: 3, figureHeight: 100, split: [1]) { index, fit in
            switch (index, fit) {
            case (1, .full): 60
            case (1, .narrow): 120
            case (1, .straddle): 80
            default: 40
            }
        }
        expect(straddled == [.full, .straddle(depth: 50), .narrow], "the paragraph over the top straddles with the figure's top 50 above its bottom, got \(straddled)")
        // The segment above a straddler is wholly above the figure's top, since the straddler's own lines reach it.
        let above = fits(count: 4, figureHeight: 100, split: [2]) { index, fit in
            index == 2 ? (fit == .full ? 60 : 120) : 40
        }
        expect(above[0] == .full && above[1] == .full, "the segments above the straddler run the whole width, got \(above)")
        // A paragraph that ends below the figure's top stays whole.
        let inside = fits(count: 2, figureHeight: 100, split: [0, 1]) { _, _ in 40 }
        expect(inside == [.narrow, .narrow], "short paragraphs wholly level with the figure are set in whole, got \(inside)")
        // A paragraph that is not a split candidate is never cut.
        let plain = fits(count: 2, figureHeight: 100) { index, _ in index == 1 ? 200 : 40 }
        expect(plain == [.full, .narrow], "a block that cannot split is set in whole, got \(plain)")
    }

    private static func theLinesLevelWithTheFigureAreCounted() {
        // Lines 15 apart; the figure's top 40 above the paragraph's bottom: the lines whose bottom is 0, 15 and 30 up are level, the one at 45 is not.
        expect(DashboardLogFloat.levelLines(depth: 40, pitch: 15) == 3, "three lines are level with a top 40 up")
        expect(DashboardLogFloat.levelLines(depth: 45, pitch: 15) == 3, "a line whose bottom is exactly at the top is above it")
        expect(DashboardLogFloat.levelLines(depth: 46, pitch: 15) == 4, "one more once the top passes it")
        expect(DashboardLogFloat.levelLines(depth: 0, pitch: 15) == 0 && DashboardLogFloat.levelLines(depth: -5, pitch: 15) == 0, "none when the figure ends below it")
        // The head is the most full-width lines that leave the last `level` lines set in.
        let tail = [9, 8, 6, 5, 3, 2]
        expect(DashboardLogFloat.headLines(level: 5, fullLines: 7, tailLines: { tail[$0] }) == 3, "head 3 leaves 5 set-in lines")
        expect(DashboardLogFloat.headLines(level: 4, fullLines: 7, tailLines: { tail[$0] }) == 3, "head 4 would leave only 3, so 3 stays")
        expect(DashboardLogFloat.headLines(level: 9, fullLines: 7, tailLines: { tail[$0] }) == 0, "a paragraph that is set in whole anyway has no head")
        expect(DashboardLogFloat.headLines(level: 12, fullLines: 7, tailLines: { tail[$0] }) == 0, "more level lines than the paragraph has")
        expect(DashboardLogFloat.headLines(level: 1, fullLines: 1, tailLines: { _ in 1 }) == 0, "one line cannot split")
    }

    private static func theFigureSetsInNothingWithoutArt() {
        let none = fits(count: 3, figureHeight: 0) { _, _ in 40 }
        expect(none == [.full, .full, .full], "with no figure every segment runs the whole width, got \(none)")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardPaneArtifactsTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
