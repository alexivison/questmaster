import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a row's fixed parts, and
/// the floors its flexible columns (a master's message, a worker's log) shrink to beside the pull request column at the rows' right edge, which is
/// as wide as the Item Section above it (`DashboardGrid`). A list too narrow to keep those floors beside the column drops it from every row at once
/// (`pullRequestColumnShown`) and the rows' headers count their pull requests as chips instead. One place, so the list's rows, the sidebar's visibility and the tests read the same
/// numbers. The App's `DashboardLayout` takes its widths from here.
public enum DashboardPageGeometry {
    /// The page's margin to the window's edges and the gap between its columns.
    public static let inset = 20.0
    public static let columnGap = 20.0
    public static let sidebarWidth = 240.0
    public static let paneWidth = 640.0

    /// What every row pads on all four sides (the row owns it; rows stack with no gap and the group's panel has none of its own).
    static let rowPadding = 10.0
    /// A master's portrait and a worker's, and the gap from either to the text column beside it (a master's message, a worker's log).
    static let masterPortrait = 50.0
    static let workerPortrait = 40.0
    static let portraitToText = 10.0
    /// A worker's row frame stands this far in from the group panel's edge on the left and on the right (the design's `Dashboard View (Master Focus)`:
    /// a worker's frame is 5 inside a master's, so its content is 5 further in on both sides). The group's panel also has this under its last worker.
    public static let workerInset = 5.0
    /// The gap from the text column to the pull request column's box, whose own 5 padding makes it 10 to the first line's icon.
    public static let textToPullRequests = 5.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// The least a master's message and a worker's log text (after its time) keep, so they stay readable, and the least a master's title and
    /// project keep before its header's rule.
    public static let masterMessageFloor = 200.0
    public static let workerLogFloor = 200.0
    public static let masterTitleFloor = 150.0

    /// The width of the pull request column: the Item Section's, at the row's right edge, drawn for every row whether it has pull requests or not.
    public static var pullRequestColumnWidth: Double { DashboardGrid.sectionWidth }

    /// What the pull request column takes from a row: the gap before it and its width.
    static var pullRequestColumnRoom: Double { textToPullRequests + pullRequestColumnWidth }

    /// What a master's row has besides its message: its padding, the portrait, the gap after it and, while the list shows the pull request
    /// column, the gap before it and its width. A worker's besides its log (with its time column): its padding, the inset of its frame on both sides, portrait and the same gaps.
    public static func masterFixed(columnShown: Bool) -> Double {
        2 * rowPadding + masterPortrait + portraitToText + (columnShown ? pullRequestColumnRoom : 0)
    }

    public static func workerFixed(columnShown: Bool) -> Double {
        2 * (rowPadding + workerInset) + workerPortrait + portraitToText + (columnShown ? pullRequestColumnRoom : 0)
    }

    /// The narrowest list that keeps the pull request column: the one whose text columns keep their floors beside it (the tightest is a worker's
    /// log). Below it the column drops from every row, and the pull requests show as count chips in each row's header (`DashboardPullRequestChips`).
    public static var pullRequestColumnMinListWidth: Double {
        max(
            masterFixed(columnShown: true) + masterMessageFloor,
            workerFixed(columnShown: true) + logTimeColumn + workerLogFloor
        )
    }

    /// Whether a list `listWidth` wide shows the pull request column. One answer for the whole list, so every row's columns stand at one x.
    public static func pullRequestColumnShown(listWidth: Double) -> Bool {
        listWidth >= pullRequestColumnMinListWidth
    }

    /// The width of a master's message in a list `listWidth` wide.
    public static func masterMessageWidth(listWidth: Double) -> Double {
        listWidth - masterFixed(columnShown: pullRequestColumnShown(listWidth: listWidth))
    }

    /// The width of a worker's log text (after its time column) in a list `listWidth` wide.
    public static func workerLogWidth(listWidth: Double) -> Double {
        listWidth - workerFixed(columnShown: pullRequestColumnShown(listWidth: listWidth)) - logTimeColumn
    }

    /// What a master's header keeps room for between its title and the Item Section when the chips show: the gap, the chips (this is the room four
    /// kinds at one digit take; a failing-CI count or `9+` takes the rule's room first) and the gap after them.
    public static let chipsRoom = 140.0

    /// The narrowest list whose rows keep every floor with the pull request column dropped: the tightest is a master's header (the title's floor,
    /// the chips' room, then the section), since the text columns need far less. A list below `pullRequestColumnMinListWidth` and above this is
    /// narrow but whole; the sidebar hides below this.
    public static var minListWidth: Double {
        max(
            masterFixed(columnShown: false) + masterMessageFloor,
            2 * rowPadding + masterTitleFloor + chipsRoom + DashboardGrid.sectionWidth,
            workerFixed(columnShown: false) + logTimeColumn + workerLogFloor
        )
    }

    /// The list's width on a page `pageWidth` wide: the page's insets, the sidebar (when shown) and the right column (when open), with a gap between
    /// each. A closed column leaves its room to the list.
    public static func listWidth(pageWidth: Double, sidebarShown: Bool, columnShown: Bool = true) -> Double {
        pageWidth - 2 * inset - (columnShown ? paneWidth + columnGap : 0) - (sidebarShown ? sidebarWidth + columnGap : 0)
    }

    /// The page width from which the sidebar shows: the one that leaves the list its minimum beside the sidebar and the right column, if it is open.
    public static func minPageWidthWithSidebar(columnShown: Bool = true) -> Double {
        2 * inset + sidebarWidth + columnGap + minListWidth + (columnShown ? columnGap + paneWidth : 0)
    }

    /// `minPageWidthWithSidebar` with the column open.
    public static var minPageWidthWithSidebar: Double { minPageWidthWithSidebar(columnShown: true) }
}
