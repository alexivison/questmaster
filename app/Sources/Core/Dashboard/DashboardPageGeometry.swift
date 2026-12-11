import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a row's fixed parts, and
/// the floors its flexible columns (a master's message, a worker's log) shrink to beside the pull request column at the rows' right edge, which is
/// as wide as the Item Section above it (`DashboardGrid`). One place, so the list's rows, the sidebar's visibility and the tests read the same
/// numbers. The App's `DashboardLayout` takes its widths from here.
public enum DashboardPageGeometry {
    /// The page's margin to the window's edges and the gap between its columns.
    public static let inset = 20.0
    public static let columnGap = 20.0
    public static let sidebarWidth = 240.0
    public static let paneWidth = 560.0

    /// A group's panel padding, which is also the gap between the rows of a group.
    static let rowPadding = 10.0
    /// A master's portrait and a worker's, and the gap from either to the text column beside it (a master's message, a worker's log).
    static let masterPortrait = 50.0
    static let workerPortrait = 40.0
    static let portraitToText = 10.0
    /// A worker's row stands this far in from a master's left edge (title and portrait both).
    public static let workerIndent = 25.0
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

    /// What a master's row has besides its message: its panel padding, the portrait, the gap after it and the gap before the pull request column.
    /// A worker's besides its log (with its time column): its padding, indent, portrait and the same gaps.
    public static var masterFixed: Double { 2 * rowPadding + masterPortrait + portraitToText + textToPullRequests + pullRequestColumnWidth }
    public static var workerFixed: Double {
        2 * rowPadding + workerIndent + workerPortrait + portraitToText + textToPullRequests + pullRequestColumnWidth
    }

    /// The width of a master's message in a list `listWidth` wide.
    public static func masterMessageWidth(listWidth: Double) -> Double {
        listWidth - masterFixed
    }

    /// The width of a worker's log text (after its time column) in a list `listWidth` wide.
    public static func workerLogWidth(listWidth: Double) -> Double {
        listWidth - workerFixed - logTimeColumn
    }

    /// The narrowest list whose rows keep every floor beside the pull request column: the tightest is a worker's.
    public static var minListWidth: Double {
        max(
            masterFixed + masterMessageFloor,
            // A master's header: its title, the 10 to its rule, then the section.
            2 * rowPadding + masterTitleFloor + DashboardGrid.gap + DashboardGrid.sectionWidth,
            workerFixed + logTimeColumn + workerLogFloor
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
