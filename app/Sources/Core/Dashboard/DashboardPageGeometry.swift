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
    /// An open artifact (the Artifacts panel's viewer) widens the right column to this share of the page's width (decided 2026-12-15; the terminal view's viewer
    /// dock takes 30% of the window, which is under the pane's 640 on every window narrower than 2133, so it would narrow the column), never under `paneWidth`.
    public static let viewerColumnFraction = 0.45

    /// What every row pads on all four sides (the row owns it; rows stack with no gap and the group's panel has none of its own).
    static let rowPadding = 10.0
    /// A master's portrait and a worker's, and the gap from either to the text column beside it (a master's message, a worker's log).
    static let masterPortrait = 50.0
    static let workerPortrait = 40.0
    static let portraitToText = 10.0
    /// A worker's row frame stands this far in from the group panel's edge on the left and on the right (the design's `Dashboard View (Master Focus)`:
    /// a worker's frame is 5 inside a master's, so its content is 5 further in on both sides). The group's panel also has this under its last worker: one
    /// number for the three sides, so the room under the last worker can never differ from the room at its sides (decided 2026-12-16; 2026-12-15 had made the
    /// bottom 10, which measured twice the sides').
    public static let workerInset = 5.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// The group's right column (the design `List Item`): its lines' boxes are as wide as the master's Item Section (`DashboardGrid.sectionWidth`, the project
    /// pill, the age and the health bar of a master's header; decided 2026-12-15) and end `rowPadding` from the card's edge, where a master's content ends, so
    /// the column's left edge is the section's and it stands straight under it. The width is read from the grid, never restated, so a font that widens the
    /// age cell widens the column with it. `groupColumnGap` stands between the workers' frames and the box.
    public static var groupColumnWidth: Double { DashboardGrid.sectionWidth }
    public static let groupColumnGap = 10.0
    /// What the right column takes from a worker's frame row on its side: the gap, the column and its margin to the card's edge, less the `workerInset` the
    /// frame keeps from that edge already.
    static var groupColumnRoom: Double { groupColumnGap + groupColumnWidth + rowPadding - workerInset }

    /// The gap between the items of a header line (the title, the rule, the health bar).
    public static let headerItemGap = 10.0
    /// A worker's health bar stands in one place whether or not its group has a right column: where the column's room ends the frame when it is shown
    /// (decided 2026-12-15). A card with no right column (`columnShown` true, the group has none) gives the workers the card's width, so the header's rule
    /// carries on past the bar by this much, to the frame's edge: the room the column would take (`groupColumnRoom`) less the gap after the bar. Only the
    /// rule and the log text take the extra width; the bar does not move.
    public static var workerHeaderTrailRule: Double { groupColumnRoom - headerItemGap }

    /// Whether a worker's header draws the rule past its health bar (`workerHeaderTrailRule`): the list is wide enough for the group's right column
    /// (`groupColumnShown`) but this group has none (`columnPresent` false). A narrow list drops the column from every card and keeps the bar at the line's
    /// end, with the chips before it.
    public static func workerHeaderTrails(listWidth: Double, columnPresent: Bool) -> Bool {
        groupColumnShown(listWidth: listWidth) && !columnPresent
    }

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

    /// The width of the pull requests' grid in a card with no workers and no artifacts: the card's width less its padding on both sides.
    public static func pullRequestGridWidth(listWidth: Double) -> Double {
        artifactGridWidth(listWidth: listWidth, hasRightColumn: false)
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

    /// The right column's width on a page `pageWidth` wide: `paneWidth`, or with an artifact open (`viewerOpen`) `viewerColumnFraction` of the page, whole points,
    /// never under `paneWidth` and never so wide that the list falls under its minimum (`minListWidth`) beside the sidebar. Whether the sidebar shows is
    /// decided by the narrow column (`minPageWidthWithSidebar`), so opening an artifact never hides it, and with it the filters it carries. A window
    /// too narrow for the sidebar and the minimum list keeps `paneWidth`.
    public static func columnWidth(viewerOpen: Bool, pageWidth: Double) -> Double {
        guard viewerOpen else {
            return paneWidth
        }
        let sidebarShown = pageWidth >= minPageWidthWithSidebar
        let room = pageWidth - 2 * inset - columnGap - minListWidth - (sidebarShown ? sidebarWidth + columnGap : 0)
        return max(paneWidth, min((pageWidth * viewerColumnFraction).rounded(), room.rounded(.down)))
    }

    /// The list's width on a page `pageWidth` wide: the page's insets, the sidebar (when shown) and the right column (when open, `columnWidth` wide), with a gap
    /// between each. A closed column leaves its room to the list.
    public static func listWidth(pageWidth: Double, sidebarShown: Bool, columnShown: Bool = true, columnWidth: Double = paneWidth) -> Double {
        pageWidth - 2 * inset - (columnShown ? columnWidth + columnGap : 0) - (sidebarShown ? sidebarWidth + columnGap : 0)
    }

    /// The page width from which the sidebar shows: the one that leaves the list its minimum beside the sidebar and the right column, if it is open.
    public static func minPageWidthWithSidebar(columnShown: Bool = true) -> Double {
        2 * inset + sidebarWidth + columnGap + minListWidth + (columnShown ? columnGap + paneWidth : 0)
    }

    /// `minPageWidthWithSidebar` with the column open.
    public static var minPageWidthWithSidebar: Double { minPageWidthWithSidebar(columnShown: true) }
}
