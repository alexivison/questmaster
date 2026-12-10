import Foundation

/// The room a worker's log has in its row: how many of its newest feed entries, and how many text lines in all, it may draw.
///
/// A row is as tall as its tallest column (`DashboardRowView.workerContent`), and a worker's pull request column grows with its pull
/// requests, 37 each, with no cap. Under three entries and four lines (the base room) the log has the height it always had; a row taller
/// than that because of its pull requests lets the log use the height: the line budget is the larger of 4 and the lines that fit, and the
/// entries are as many as single lines would fit. The log never makes the row taller than the pull request column (or the base room)
/// would: `DashboardModel.workerTextLines` stops at `height`, so the budget is a ceiling and the height is the rule.
public struct DashboardLogBudget: Equatable, Sendable {
    /// One text line's pitch and the gap between entries in a worker's log, as `WorkerChatLineStyle.dashboard` sets them (an entry of `n` lines is
    /// `n * linePitch` tall, entries `entryGap` apart), and the height of one pull request row in the Dashboard style
    /// (`WatcherRowStyle.dashboard`). The App's styles take their numbers from here.
    public static let linePitch: Double = 15
    public static let entryGap: Double = 5
    public static let pullRequestRowHeight: Double = 37
    /// The most entries a log ever reads and draws, whatever its row's height: the pull request column has no cap, so this bounds the read.
    public static let entryCeiling = 20

    /// The most lines the log draws, the most entries, and the height they may fill.
    public let lines: Int
    public let entries: Int
    public let height: Double

    /// The room of a worker whose pull request column holds `pullRequestCount` rows: the column's height, or the base room (the height of
    /// `DashboardModel.workerEntryLimit` entries sharing `DashboardModel.textLineBudget` lines, the most the log drew before it grew),
    /// whichever is taller.
    public init(pullRequestCount: Int) {
        let base = Self.height(lines: DashboardModel.textLineBudget, entries: DashboardModel.workerEntryLimit)
        let room = max(base, Double(max(pullRequestCount, 0)) * Self.pullRequestRowHeight)
        // Entries of one line each are the most that fit; lines are counted as entries of the two lines a wrap allows, the fewest gaps.
        let singles = Int(((room + Self.entryGap) / (Self.linePitch + Self.entryGap)).rounded(.down))
        entries = max(DashboardModel.workerEntryLimit, min(Self.entryCeiling, singles))
        var fit = 0
        while fit < DashboardModel.workerEntryLineLimit * entries,
              Self.height(lines: fit + 1, entries: (fit + 2) / DashboardModel.workerEntryLineLimit) <= room {
            fit += 1
        }
        lines = max(DashboardModel.textLineBudget, fit)
        height = room
    }

    /// The base room: no pull request column taller than the log's own height.
    public static let base = DashboardLogBudget(pullRequestCount: 0)

    /// The height of `lines` text lines shared by `entries` entries.
    public static func height(lines: Int, entries: Int) -> Double {
        Double(lines) * linePitch + Double(max(entries - 1, 0)) * entryGap
    }
}
