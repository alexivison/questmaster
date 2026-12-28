import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a card's fixed parts, and
/// the width under which a group's section (`DashboardGroupSection`: its pull requests and artifacts) drops from every group at once (`groupSectionShown`),
/// and the rows count their pull requests as chips instead. One place, so the list's rows, the sidebar's visibility and the tests read the same numbers.
/// The App's `DashboardLayout` takes its widths from here.
public enum DashboardPageGeometry {
    /// The page's margin to the window's edges and the gap between its columns.
    public static let inset = 20.0
    public static let columnGap = 20.0
    public static let sidebarWidth = 240.0
    /// The terminal view's dock takes it too (`DockWidthPreference.panelWidth`).
    public static let paneWidth = 640.0
    /// An open artifact (the Artifacts panel's viewer) widens the right column to this share of the page's width (decided 2026-12-15; the terminal view's viewer
    /// dock takes 30% of the window, which is under the pane's 640 on every window narrower than 2133, so it would narrow the column), never under `paneWidth`.
    public static let viewerColumnFraction = 0.45
    /// The least width the page's terminal takes, and the most, as a share of the page.
    public static let terminalMinWidth = 640.0
    public static let terminalFraction = 0.45

    /// What every row pads on all four sides (the row owns it; rows stack with no gap and the group's panel has none of its own).
    static let rowPadding = 10.0
    /// A master's portrait, and the gap from it to the text column beside it.
    static let masterPortrait = 50.0
    static let portraitToText = 10.0
    /// The workers' frames stop this far from the group panel's right edge, and the panel has this under its last expanded worker.
    public static let workerInset = 10.0
    /// An expanded worker's row frame starts this far in from the panel's left edge, so its portrait stands under the master's title and the room under the
    /// master's portrait stays empty (decided 2026-12-24, the user: masters and workers should be more distinct; it was 10, the portraits centred).
    public static let workerIndent = masterPortrait + portraitToText

    /// Between two things side by side in a card: two workers' frames, and the section's two columns.
    public static let cardColumnGap = 10.0

    /// A line of the group's artifacts (`DashboardArtifactRow(shape: .group)`): its padding on each side, the icon's column, and the gap after the icon and
    /// between the title, the project and the date.
    public static let groupLinePadding = 5.0
    public static let groupLineIcon = 15.0
    public static let groupLineItemGap = 10.0
    /// What a line holds besides its title and what follows it: the padding on both sides, the icon and the gap after it.
    public static var groupLineFixed: Double { 2 * groupLinePadding + groupLineIcon + groupLineItemGap }

    /// The least a column of a group's section keeps.
    public static let groupSectionColumnMinWidth = 300.0

    /// The narrowest list that keeps the group's section: the card's padding, its two columns at their least and the gap between them. Below it the section
    /// drops from every group (the artifacts are not listed, the pane has them), and the pull requests show as count chips on each row
    /// (`DashboardPullRequestChips`).
    public static let groupSectionMinListWidth = 2 * rowPadding + 2 * groupSectionColumnMinWidth + cardColumnGap

    /// Whether a list `listWidth` wide shows the group's section. One answer for the whole list.
    public static func groupSectionShown(listWidth: Double) -> Bool {
        listWidth >= groupSectionMinListWidth
    }

    /// The room a card's workers have from `indent` in, to `workerInset` before the card's right edge.
    static func workersRoom(listWidth: Double, indent: Double) -> Double {
        listWidth - workerInset - indent
    }

    /// Each of the section's two columns in a list `listWidth` wide, whole points.
    public static func groupSectionColumnWidth(listWidth: Double) -> Double {
        ((listWidth - 2 * rowPadding - cardColumnGap) / 2).rounded(.down)
    }

    /// The narrowest list the page is laid out for; the sidebar hides below it.
    public static let minListWidth = 780.0

    /// The page width from which the sidebar shows: the one that leaves the list its minimum beside the sidebar and the right column, if it is open.
    public static func minPageWidthWithSidebar(columnShown: Bool = true) -> Double {
        2 * inset + sidebarWidth + columnGap + minListWidth + (columnShown ? columnGap + paneWidth : 0)
    }

    /// `minPageWidthWithSidebar` with the column open.
    public static var minPageWidthWithSidebar: Double { minPageWidthWithSidebar(columnShown: true) }
}

/// Which of the page's columns show at a page width, and how wide each is. Left to right: sidebar, list, terminal, right column.
public struct DashboardPagePlan: Equatable, Sendable {
    public let sidebarShown: Bool
    public let listWidth: Double
    /// Nil while the page shows no terminal.
    public let terminalWidth: Double?
    public let columnShown: Bool
    /// The right column's own width: the pane's, or the wider viewer's. Where the terminal covers the column, the width it has without the terminal.
    public let columnWidth: Double
    /// Whether the page has room for the right column beside a terminal: list, terminal and column each at its least.
    public let columnFitsBesideTerminal: Bool
}

extension DashboardPageGeometry {
    /// The page's columns, in one place: the view and its menus' shadow layout read the same plan. `sidebarWanted` is the user's choice
    /// (`DashboardSidebarPreference`); a page too narrow hides the sidebar all the same. A closed column leaves its room to the list.
    ///
    /// Unless it stands beside a terminal, an artifact open in the column's viewer (`viewerOpen`) widens the column to `viewerColumnFraction` of the page, whole points, never
    /// under `paneWidth` and never so wide that the list falls under its minimum (`minListWidth`) beside the sidebar. Whether the sidebar shows is decided by
    /// the narrow column, so opening an artifact never hides it, and with it the filters it carries. A window too narrow for the sidebar and the minimum
    /// list keeps `paneWidth`.
    public static func plan(
        pageWidth: Double, sidebarWanted: Bool, terminalOpen: Bool, columnOpen: Bool, viewerOpen: Bool
    ) -> DashboardPagePlan {
        // A terminal takes the room the right column would have: the sidebar hides below list + terminal at their least.
        let minWithSidebar = terminalOpen
            ? 2 * inset + sidebarWidth + columnGap + minListWidth + columnGap + terminalMinWidth
            : minPageWidthWithSidebar(columnShown: columnOpen)
        let sidebarShown = sidebarWanted && pageWidth >= minWithSidebar
        let available = pageWidth - 2 * inset - (sidebarShown ? sidebarWidth + columnGap : 0)
        let fits = available >= minListWidth + columnGap + terminalMinWidth + columnGap + paneWidth
        let columnShown = columnOpen && (!terminalOpen || fits)
        let columnWidth: Double
        if viewerOpen, !(terminalOpen && fits) {
            // The room is what the sidebar leaves beside an open column, also while the column is closed.
            let sidebarBesideColumn = sidebarWanted && pageWidth >= minPageWidthWithSidebar(columnShown: true)
            let room = pageWidth - 2 * inset - columnGap - minListWidth - (sidebarBesideColumn ? sidebarWidth + columnGap : 0)
            columnWidth = max(paneWidth, min((pageWidth * viewerColumnFraction).rounded(), room.rounded(.down)))
        } else {
            columnWidth = paneWidth
        }
        let columnRoom = columnShown ? columnWidth + columnGap : 0
        var terminalWidth: Double?
        if terminalOpen {
            let room = available - columnRoom - columnGap - minListWidth
            terminalWidth = max(terminalMinWidth, min((pageWidth * terminalFraction).rounded(), room.rounded(.down)))
        }
        let listWidth = available - columnRoom - (terminalWidth.map { $0 + columnGap } ?? 0)
        return DashboardPagePlan(
            sidebarShown: sidebarShown, listWidth: listWidth, terminalWidth: terminalWidth,
            columnShown: columnShown, columnWidth: columnWidth, columnFitsBesideTerminal: fits
        )
    }
}
