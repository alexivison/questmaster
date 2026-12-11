import Foundation

/// The Item Section at the right edge of every Battle Report row's header line, master and worker alike (`Dashboard Item Section.svg`): three cells
/// side by side, 10 apart, so a cell stands at one x down the whole list and the list scans vertically. Left to right: the **state** (the state tag
/// with the turn's time, then a rule filling the rest of the cell), the **age** (the clock glyph and `2d 3h 40m`, then a rule filling the rest), and
/// the **health** bar, last. The rules run from the end of each cell's content to the cell's end, whatever the tag's length, so a line always
/// reaches the next item.
///
/// Each cell is 150 wide. That is the floor: each text cell is as wide as its widest realistic content in the page's font plus the rule's start,
/// rounded up to the 5 rhythm (the app measures the font at launch and calls `fit`; until then the widths are the designed ones;
/// `testDashboardGridCellsHoldTheirWidestContent` measures them again), so a font whose glyphs are wider widens a cell and never clips it.
/// The health bar is a drawn bar and keeps its width. Nothing drops: the pull request column under the section narrows the row's text instead.
public enum DashboardGrid {
    /// The cells, left to right.
    public enum Cell: CaseIterable, Sendable {
        case state, age, health
    }

    /// The gap between cells, and between a cell's content and its rule.
    public static let gap = 10.0

    public static func width(of cell: Cell) -> Double {
        fitted[cell] ?? designed(cell)
    }

    /// The designed widths: the least a cell is, and what it is until the app has measured the font it runs in.
    static func designed(_ cell: Cell) -> Double {
        150
    }

    /// The cells' widths as measured in the page's font (`fit`); empty until then. Set once at launch, before the page lays out, on the main thread.
    nonisolated(unsafe) private static var fitted: [Cell: Double] = [:]

    /// Sizes the cells from their widest content as measured in the page's font (the content alone; the rule's gap is added here): each is the larger
    /// of its designed width and `measured` plus the gap rounded up to the 5 rhythm, so the fonts the designed widths fit keep them and a wider font
    /// never clips a cell. The health bar is a drawn bar and keeps its width.
    public static func fit(measured: [Cell: Double]) {
        fitted = Dictionary(uniqueKeysWithValues: measured.filter { $0.key != .health }.map {
            ($0.key, max(designed($0.key), ((($0.value + gap) / 5).rounded(.up)) * 5))
        })
    }

    /// The width of `cells` side by side.
    public static func width(of cells: [Cell]) -> Double {
        cells.map(width(of:)).reduce(0, +) + gap * Double(max(cells.count - 1, 0))
    }

    /// The section's width: every cell and the gaps between them (470 designed). The pull request column below it is as wide.
    public static var sectionWidth: Double { width(of: Cell.allCases) }
}
