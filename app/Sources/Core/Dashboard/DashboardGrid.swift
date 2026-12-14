import Foundation

/// The Item Section at the right edge of a Battle Report master's header line (`Dashboard Item Section.svg`): three cells side by side, 10 apart, so a
/// cell stands at one x down the whole list and the list scans vertically. Left to right: the **project** (its pill, then a rule filling the rest of
/// the cell), the **age** (its pill, `2d 3h 40m` with the clock, then a rule filling the rest), and the **health** bar, last. The rules run from the
/// end of each cell's pill to the cell's end, so a line always reaches the next item. A worker's header has no section: its health bar stands where
/// the section's would, beside the pull request column, which is as wide as the section.
///
/// Each cell is 150 wide. That is the floor: the age cell is as wide as its widest realistic pill in the page's font plus the rule's start, rounded up
/// to the 5 rhythm (the app measures the font at launch and calls `fit`; until then the widths are the designed ones;
/// `testDashboardGridCellsHoldTheirWidestContent` measures them again), so a font whose glyphs are wider widens the cell and never clips it. The
/// project cell is not measured: a long name is cut at its tail inside the cell. The health bar is a drawn bar and keeps its width. Nothing drops:
/// the pull request column under the section narrows the row's text instead.
public enum DashboardGrid {
    /// The cells, left to right.
    public enum Cell: CaseIterable, Sendable {
        case project, age, health
    }

    /// The gap between cells.
    public static let gap = 10.0

    /// The gap between a cell's pill and its rule: 5, as the design draws it.
    public static let ruleGap = 5.0

    public static func width(of cell: Cell) -> Double {
        fitted[cell] ?? designed(cell)
    }

    /// The designed widths: the least a cell is, and what it is until the app has measured the font it runs in.
    static func designed(_ cell: Cell) -> Double {
        150
    }

    /// The cells' widths as measured in the page's font (`fit`); empty until then. Set once at launch, before the page lays out, on the main thread.
    nonisolated(unsafe) private static var fitted: [Cell: Double] = [:]

    /// Sizes the age cell from its widest content as measured in the page's font (the pill alone; the rule's gap is added here): it is the larger of
    /// its designed width and `measured` plus the gap rounded up to the 5 rhythm, so the fonts the designed width fits keep it and a wider font never
    /// clips the cell. The project cell cuts its name instead, and the health bar is a drawn bar: both keep their width.
    public static func fit(measured: [Cell: Double]) {
        fitted = Dictionary(uniqueKeysWithValues: measured.filter { $0.key == .age }.map {
            ($0.key, max(designed($0.key), ((($0.value + ruleGap) / 5).rounded(.up)) * 5))
        })
    }

    /// The width of `cells` side by side.
    public static func width(of cells: [Cell]) -> Double {
        cells.map(width(of:)).reduce(0, +) + gap * Double(max(cells.count - 1, 0))
    }

    /// The section's width: every cell and the gaps between them (470 designed). The pull request column below it is as wide.
    public static var sectionWidth: Double { width(of: Cell.allCases) }
}
