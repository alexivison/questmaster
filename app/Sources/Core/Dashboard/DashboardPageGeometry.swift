import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a row's fixed parts, and
/// the floors its flexible columns (the pull requests, a master's message, a worker's log) shrink to. One place, so the list's rows, the sidebar's
/// visibility and the tests read the same numbers. The App's `DashboardLayout` takes its widths from here.
public enum DashboardPageGeometry {
    /// The page's margin to the window's edges and the gap between its columns.
    public static let inset = 20.0
    public static let columnGap = 20.0
    public static let sidebarWidth = 240.0
    public static let paneWidth = 560.0

    /// A row's padding and the fixed parts left of and between its columns.
    static let rowPadding = 10.0
    static let masterPortrait = 70.0
    static let masterTextGap = 10.0
    /// The gap between a column and the pull request column after it: a master's message ends this far short of it, a worker's log
    /// `textGutter - workerPullRequestShift` short (the worker's column stands `workerPullRequestShift` left).
    static let textGutter = 20.0
    static let workerPullRequestShift = 10.0
    static let workerIndent = 45.0
    /// A worker's row plate: wide enough that a worker title at its longest (16 runes, `session/start.go`) shows whole beside a running
    /// turn time (`00h00m`) in the UI font, which follows the terminal's family (12pt semibold title, 11pt time). JetBrains Mono needs 50 to
    /// the title, 115.2 of title, the 5 gap, 39.6 of time and the 13 inset (222.8); the system monospaced fallback, used when the family is
    /// missing, needs 118.7 and 40.8 (227.5). So 230 (widened from the design's 200 on 2026-12-10).
    public static let workerPlate = 230.0
    static let plateToText = 10.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// The pull request column's width when there is room, and the floor it shrinks to (its titles ellipsise; the author and tag stay).
    public static let pullRequestWidth = 450.0
    public static let pullRequestFloor = 250.0
    /// The least a master's message and a worker's log text (after its time) keep, so they stay readable.
    public static let masterMessageFloor = 200.0
    public static let workerLogFloor = 200.0

    /// What a master's row has besides its message and pull request column, and a worker's besides its log (with its time column) and pull
    /// request column.
    public static var masterFixed: Double { 2 * rowPadding + masterPortrait + masterTextGap + textGutter }
    public static var workerFixed: Double {
        2 * rowPadding + workerIndent + workerPlate + plateToText + (textGutter - workerPullRequestShift) + workerPullRequestShift
    }

    /// The width of the pull request column in a list `listWidth` wide: its full width while the worker rows (the tightest) keep their log's
    /// floor, else what is left, down to its floor. Master and worker rows take the same width, so their columns stand alike.
    public static func pullRequestColumnWidth(listWidth: Double) -> Double {
        let room = listWidth - workerFixed - logTimeColumn - workerLogFloor
        return min(pullRequestWidth, max(pullRequestFloor, room))
    }

    /// The narrowest list whose rows with pull requests keep every column at its floor.
    public static var minListWidth: Double {
        max(
            masterFixed + masterMessageFloor + pullRequestFloor,
            workerFixed + logTimeColumn + workerLogFloor + pullRequestFloor
        )
    }

    /// The list's width on a page `pageWidth` wide: the page's insets, the sidebar (when shown) and the pane, with a gap between each.
    public static func listWidth(pageWidth: Double, sidebarShown: Bool) -> Double {
        pageWidth - 2 * inset - paneWidth - columnGap - (sidebarShown ? sidebarWidth + columnGap : 0)
    }

    /// The page width from which the sidebar shows: the one that leaves the list its minimum beside the sidebar and the pane.
    public static var minPageWidthWithSidebar: Double {
        2 * inset + sidebarWidth + columnGap + minListWidth + columnGap + paneWidth
    }
}
