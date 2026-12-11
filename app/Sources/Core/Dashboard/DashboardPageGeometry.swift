import Foundation

/// The Battle Report's page geometry that decides how wide its columns may get: the page's insets and fixed columns, a row's fixed parts, and
/// the floors its flexible columns (a master's message, a worker's log) shrink to beside the grid at the rows' right edge (`DashboardGrid`). One
/// place, so the list's rows, the sidebar's visibility and the tests read the same numbers. The App's `DashboardLayout` takes its widths from here.
public enum DashboardPageGeometry {
    /// The page's margin to the window's edges and the gap between its columns.
    public static let inset = 20.0
    public static let columnGap = 20.0
    public static let sidebarWidth = 240.0
    public static let paneWidth = 560.0

    /// A row's padding and the fixed parts left of and between its columns.
    static let rowPadding = 10.0
    /// A master's portrait, and the gap from it to its header line and message beside it.
    static let masterPortrait = 50.0
    static let masterTextGap = 10.0
    /// The gap between a row's text (a worker's log) and the grid after it.
    public static let textGutter = 20.0
    /// A worker's plate stands half the master's portrait plus 10 in from the row's left edge (the hairline starts under the portrait's centre).
    static let workerIndent = masterPortrait / 2 + 10
    /// A worker's head in a row (its portrait, then its title over its model and effort; the plate it replaced on 2026-12-11 was as wide): wide
    /// enough that a worker title at its longest (16 runes, `session/start.go`) shows whole beside the 45 portrait in the UI font, which follows
    /// the terminal's family (12pt semibold), or the system monospaced fallback used when the family is missing.
    public static let workerPlateDesigned = 230.0
    public static var workerPlate: Double { workerPlateDesigned + plateGrowth }

    /// How much wider than `workerPlateDesigned` the plate must be for the 16-rune title in the page's font (`fitPlate`); 0 until measured, and for a font the 230
    /// already holds, which is every monospaced one in use.
    nonisolated(unsafe) private static var plateGrowth = 0.0

    /// Widens the plate by `shortfall` (how far the longest title overruns the room beside the portrait), rounded up to the 5 rhythm.
    public static func fitPlate(shortfall: Double) {
        plateGrowth = max(0, (shortfall / 5).rounded(.up) * 5)
    }
    static let plateToText = 10.0
    /// The time column of a log entry (the Dashboard style's `timeColumnWidth` is at most this).
    public static let logTimeColumn = 40.0

    /// The least a master's message and a worker's log text (after its time) keep, so they stay readable, and the least a master's title and
    /// project keep before its header's rule.
    public static let masterMessageFloor = 200.0
    public static let workerLogFloor = 200.0
    public static let masterTitleFloor = 150.0

    /// What a master's row has besides its message: its padding, the portrait and the gap after it. A worker's besides its log (with its time
    /// column) and grid: its padding, indent, plate and the gaps either side of the log.
    public static var masterFixed: Double { 2 * rowPadding + masterPortrait + masterTextGap }
    public static var workerFixed: Double { 2 * rowPadding + workerIndent + workerPlate + plateToText + textGutter }

    /// The width of a worker's log text (after its time column) in a list `listWidth` wide beside a grid `gridWidth` wide.
    public static func workerLogWidth(listWidth: Double, gridWidth: Double) -> Double {
        listWidth - workerFixed - logTimeColumn - gridWidth
    }

    /// The narrowest list whose rows keep every floor beside the grid's cells that never drop: the tightest is a worker's.
    public static var minListWidth: Double {
        max(
            masterFixed + masterTitleFloor + textGutter + DashboardGrid.width(of: DashboardGrid.floorCells),
            masterFixed + masterMessageFloor,
            workerFixed + logTimeColumn + workerLogFloor + DashboardGrid.width(of: DashboardGrid.floorCells)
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
