import Foundation
import QuestmasterCore

/// The room a worker's log has in its row: three entries and four lines under the pull request column's height, the column's height above it.
struct DashboardLogBudgetTests {
    static func run() {
        theBaseRoomIsWhatTheLogAlwaysHad()
        theRoomGrowsWithThePullRequestColumn()
        theBudgetIsBoundedWhateverTheColumn()
        theLogFillsTheRowAndNeverPassesIt()
        theBaseRoomLeavesTheTextAsItWas()
        theStylesAgreeWithTheMetrics()
        print("DashboardLogBudgetTests: all tests passed")
    }

    private static func line(_ id: String) -> WorkerChatLine {
        WorkerChatLine(id: id, time: "09:00", agent: "codex", segments: [WorkerChatSegment(id, .normal)], showsName: false)
    }

    private static func theBaseRoomIsWhatTheLogAlwaysHad() {
        for count in [-1, 0, 1, 2] {
            let budget = DashboardLogBudget(pullRequestCount: count)
            expect(budget.lines == 4 && budget.entries == 3, "\(count) pull requests leave 3 entries and 4 lines, got \(budget.entries) and \(budget.lines)")
            expect(budget.height == (count == 2 ? 74 : 70), "and the room of the base or of two pull request rows (74), got \(budget.height)")
        }
        expect(DashboardLogBudget.base == DashboardLogBudget(pullRequestCount: 0), "base is the room of no pull requests")
        expect(DashboardLogBudget.height(lines: 4, entries: 3) == 70, "four lines in three entries are 4 x 15 and two gaps of 5")
    }

    private static func theRoomGrowsWithThePullRequestColumn() {
        let table: [(count: Int, entries: Int, lines: Int, height: Double)] = [
            (3, 5, 6, 111), (4, 7, 8, 148), (5, 9, 10, 185), (6, 11, 12, 222),
        ]
        for row in table {
            let budget = DashboardLogBudget(pullRequestCount: row.count)
            expect(budget.entries == row.entries && budget.lines == row.lines && budget.height == row.height,
                   "\(row.count) pull requests give \(row.entries) entries, \(row.lines) lines and \(row.height) tall, got \(budget.entries), \(budget.lines), \(budget.height)")
            expect(DashboardLogBudget.height(lines: budget.lines, entries: (budget.lines + 1) / 2) <= budget.height, "\(row.count): the lines fit as entries of two")
            expect(DashboardLogBudget.height(lines: budget.lines + 1, entries: (budget.lines + 2) / 2) > budget.height, "\(row.count): one line more would not")
        }
    }

    private static func theBudgetIsBoundedWhateverTheColumn() {
        let huge = DashboardLogBudget(pullRequestCount: 10_000)
        expect(huge.entries == DashboardLogBudget.entryCeiling, "the entries stop at the ceiling, got \(huge.entries)")
        expect(huge.lines == DashboardModel.workerEntryLineLimit * DashboardLogBudget.entryCeiling, "and the lines at two each, got \(huge.lines)")
    }

    /// For every pull request count and every pattern of entry lengths: the text takes no more than the room, no more lines than the
    /// budget, no entry past two lines, and when the entries have more text than fits it fills the room to within one line.
    private static func theLogFillsTheRowAndNeverPassesIt() {
        let patterns: [[Int]] = [[1], [2], [1, 2], [2, 1, 1], [3], [1, 1, 1, 1]]
        for count in 0...12 {
            let budget = DashboardLogBudget(pullRequestCount: count)
            for pattern in patterns {
                let lines = (0..<60).map { line("l\($0)") }
                let natural = { (entry: WorkerChatLine) in pattern[Int(entry.id.dropFirst())! % pattern.count] }
                let shown = DashboardModel.workerTextLines(from: lines, budget: budget, naturalLines: natural)
                let total = shown.map(\.lineLimit).reduce(0, +)
                let height = DashboardLogBudget.height(lines: total, entries: shown.count)
                expect(height <= budget.height, "\(count) pull requests, \(pattern): \(height) passes the room \(budget.height)")
                expect(total <= budget.lines && shown.count <= budget.entries && shown.allSatisfy { $0.lineLimit <= 2 && $0.lineLimit >= 1 },
                       "\(count) pull requests, \(pattern): the budget and the wrap hold")
                expect(budget.height - height < 2 * (DashboardLogBudget.linePitch + DashboardLogBudget.entryGap) || shown.count == budget.entries || total == budget.lines,
                       "\(count) pull requests, \(pattern): the log leaves \(budget.height - height) empty of \(budget.height)")
                let ids = shown.map(\.id)
                expect(ids == ids.sorted { Int($0.dropFirst())! < Int($1.dropFirst())! } && ids.last == "l59", "\(count): the newest entries show, oldest first")
            }
        }
        // A tall row of three pull requests: six lines of two-line entries.
        let three = DashboardLogBudget(pullRequestCount: 3)
        let long = DashboardModel.workerTextLines(from: (0..<10).map { line("l\($0)") }, budget: three, naturalLines: { _ in 2 })
        expect(long.map(\.lineLimit) == [2, 2, 2] && long.map(\.id) == ["l7", "l8", "l9"], "three pull requests let three wrapping entries show")
        let short = DashboardModel.workerTextLines(from: (0..<10).map { line("l\($0)") }, budget: three, naturalLines: { _ in 1 })
        expect(short.count == 5, "and five short ones (a sixth would pass 111), got \(short.count)")
    }

    /// With none to two pull requests the text is what it was: the newest three entries sharing four lines.
    private static func theBaseRoomLeavesTheTextAsItWas() {
        let patterns: [[Int]] = [[1], [2], [1, 2], [2, 1, 1], [2, 2, 1], [3, 1]]
        for count in 0...2 {
            for pattern in patterns {
                let lines = (0..<8).map { line("l\($0)") }
                let natural = { (entry: WorkerChatLine) in pattern[Int(entry.id.dropFirst())! % pattern.count] }
                let grown = DashboardModel.workerTextLines(from: lines, budget: DashboardLogBudget(pullRequestCount: count), naturalLines: natural)
                let before = DashboardModel.workerTextLines(from: lines, naturalLines: natural)
                expect(grown == before, "\(count) pull requests, \(pattern): the text is the same as with the base room")
                expect(grown.count <= 3 && grown.map(\.lineLimit).reduce(0, +) <= 4, "and takes at most three entries and four lines")
            }
        }
    }

    /// The numbers the Core budget counts with are the ones the views draw with (the App's own self-tests measure the drawn column).
    private static func theStylesAgreeWithTheMetrics() {
        expect(DashboardLogBudget.linePitch == 15 && DashboardLogBudget.entryGap == 5 && DashboardLogBudget.pullRequestRowHeight == 37, "the pitch, the gap and the pull request row")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardLogBudgetTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
