import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a card's fixed parts, and
/// the width under which the group's right column (`DashboardGroupColumns`: its pull requests and artifacts) drops from every group at once (`groupColumnShown`),
/// and the rows count their pull requests as chips instead. One place, so the list's rows, the sidebar's visibility and the tests read the same numbers.
/// The App's `DashboardLayout` takes its widths from here.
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
    /// A master's portrait, and the gap from it to the text column beside it.
    static let masterPortrait = 50.0
    static let portraitToText = 10.0
    /// An expanded worker's row frame stands this far in from the group panel's edge on the left, and the panel has this under its last worker (the v2
    /// `Dashboard View`: the worker's portrait, 30 across, is centred under the master's, 50 across; it was 5).
    public static let workerInset = 10.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// Between the workers' frames and the group's right column.
    public static let groupColumnGap = 10.0

    /// The gap between the items of a worker's header line (the title, its facts, the rule).
    public static let headerItemGap = 10.0
    /// A line of the group's artifacts (`DashboardArtifactRow(shape: .group)`): its padding on each side, the icon's column, and the gap after the icon and
    /// between the title, the project and the date.
    public static let groupLinePadding = 5.0
    public static let groupLineIcon = 15.0
    public static let groupLineItemGap = 10.0
    /// What a line holds besides its title and what follows it: the padding on both sides, the icon and the gap after it.
    public static var groupLineFixed: Double { 2 * groupLinePadding + groupLineIcon + groupLineItemGap }

    /// The narrowest list that keeps the group's right column. Below it the column drops from every group (its artifacts are not shown, the pane has them),
    /// and the pull requests show as count chips on each row (`DashboardPullRequestChips`). Two columns of collapsed items fit beside the column from here.
    public static let groupColumnMinListWidth = 805.0

    /// Whether a list `listWidth` wide shows the group's right column. One answer for the whole list.
    public static func groupColumnShown(listWidth: Double) -> Bool {
        listWidth >= groupColumnMinListWidth
    }

    /// The narrowest list the page is laid out for; the sidebar hides below it.
    public static let minListWidth = 780.0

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
