import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a row's fixed parts, and
/// the floors a worker's log shrinks to beside the group's right column (`DashboardGroupColumns`: its pull requests and artifacts). A list too narrow to
/// keep that floor drops the column from every group at once (`groupColumnShown`), and the rows' headers count their pull requests as chips instead. One
/// place, so the list's rows, the sidebar's visibility and the tests read the same numbers. The App's `DashboardLayout` takes its widths from here.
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
    /// The room under a card's last worker's frame (decided 2026-12-15; it was `workerInset`, 5, until then, the design draws 10).
    public static let workerBottomGap = 10.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// The group's right column (the design `List Item`, 2026-12-14, measured from its PNGs): its lines' boxes are 400 wide and end `rowPadding` from the
    /// card's edge (a master's content edge), and `groupColumnGap` stands between the workers' frames and the box.
    public static let groupColumnWidth = 400.0
    public static let groupColumnGap = 10.0
    /// What the right column takes from a worker's frame row on its side: the gap, the column and its margin to the card's edge, less the `workerInset` the
    /// frame keeps from that edge already.
    static var groupColumnRoom: Double { groupColumnGap + groupColumnWidth + rowPadding - workerInset }

    /// A line of the group's artifacts (`DashboardArtifactRow(shape: .group)`): its padding on each side, the icon's column, and the gap after the icon and
    /// between the title, the project and the date.
    public static let groupLinePadding = 5.0
    public static let groupLineIcon = 15.0
    public static let groupLineItemGap = 10.0
    /// What a line holds besides its title and what follows it: the padding on both sides, the icon and the gap after it.
    public static var groupLineFixed: Double { 2 * groupLinePadding + groupLineIcon + groupLineItemGap }

    /// The width of the left column's content when it holds the artifacts (a card with no workers): the list less the card's padding at the left and, at
    /// the right, either the padding (no right column) or the gap, the column and its margin.
    public static func artifactGridWidth(listWidth: Double, hasRightColumn: Bool) -> Double {
        listWidth - rowPadding - (hasRightColumn ? groupColumnGap + groupColumnWidth + rowPadding : rowPadding)
    }

    /// The least a master's message and a worker's log text (after its time) keep, so they stay readable, and the least a master's title and
    /// project keep before its header's rule.
    public static let masterMessageFloor = 200.0
    public static let workerLogFloor = 200.0
    public static let masterTitleFloor = 150.0

    /// What a master's row has besides its message: its padding, the portrait and the gap after it. The message runs the card's whole width, with no
    /// column beside it. A worker's row has, besides its log (with its time column): its padding, the inset of its frame on both sides, the portrait, the
    /// gap and, while its group has a right column, that column's room.
    public static var masterFixed: Double {
        2 * rowPadding + masterPortrait + portraitToText
    }

    public static func workerFixed(columnShown: Bool) -> Double {
        2 * (rowPadding + workerInset) + workerPortrait + portraitToText + (columnShown ? groupColumnRoom : 0)
    }

    /// The narrowest list that keeps the group's right column: the one whose worker log keeps its floor beside it. Below it the column drops from every
    /// group (its artifacts are not shown, the pane has them), and the pull requests show as count chips in each row's header (`DashboardPullRequestChips`).
    public static var groupColumnMinListWidth: Double {
        workerFixed(columnShown: true) + logTimeColumn + workerLogFloor
    }

    /// Whether a list `listWidth` wide shows the group's right column. One answer for the whole list.
    public static func groupColumnShown(listWidth: Double) -> Bool {
        listWidth >= groupColumnMinListWidth
    }

    /// The width of a master's message in a list `listWidth` wide.
    public static func masterMessageWidth(listWidth: Double) -> Double {
        listWidth - masterFixed
    }

    /// The width of a worker's log text (after its time column) in a list `listWidth` wide, when its group has a right column beside it (`columnPresent`) or
    /// not (the workers then take the card's whole width).
    public static func workerLogWidth(listWidth: Double, columnPresent: Bool) -> Double {
        listWidth - workerFixed(columnShown: columnPresent) - logTimeColumn
    }

    /// What a master's header keeps room for between its title and the Item Section when the chips show: the gap, the chips (this is the room four
    /// kinds at one digit take; a failing-CI count or `9+` takes the rule's room first) and the gap after them.
    public static let chipsRoom = 140.0

    /// The narrowest list whose rows keep every floor with the right column dropped: the tightest is a master's header (the title's floor,
    /// the chips' room, then the section), since the text columns need far less. A list below `groupColumnMinListWidth` and above this is
    /// narrow but whole; the sidebar hides below this.
    public static var minListWidth: Double {
        max(
            masterFixed + masterMessageFloor,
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
