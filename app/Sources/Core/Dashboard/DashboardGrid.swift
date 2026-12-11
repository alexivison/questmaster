import Foundation

/// Each cell is as wide as its widest realistic content in the page's font, rounded up to the 5 rhythm (the app measures the font at launch and
/// calls `fit`; until then the widths are the designed ones; `testDashboardGridCellsHoldTheirWidestContent` measures them again): the chips hold the four pull request kinds at one digit each (the chips are right-aligned in their cell, so more than that, a
/// failing-CI count or `9+`, overflows left into the gutter), the state `[Working](00h00m)`, the workers a two-digit count, the age `2d 23h 59m`.
/// The health bar is the cell's width exactly (100; the tracker fixes no master bar width, the plates' bars follow their plates).
///
/// The columns at the right edge of every Battle Report row, master and worker alike, so a column's items stand at one x down the list and scan
/// vertically: the pull request chips, the state with the turn's time, the worker count (a master's), the age clock, and the health bar, which is
/// always last. Each cell has a fixed width and its content starts at the cell's left. A narrow list drops cells from the left of the drop order
/// (`dropOrder`), the same ones on every row, so the worker's log keeps its floor.
public enum DashboardGrid {
    /// The cells, left to right.
    public enum Cell: CaseIterable, Sendable {
        case chips, state, workers, age, health
    }

    /// The gap between cells.
    public static let gap = 10.0

    public static func width(of cell: Cell) -> Double {
        fitted[cell] ?? designed(cell)
    }

    /// The designed widths, which fit both JetBrains Mono and the system monospaced fallback: the least a cell is, and what it is until the app has
    /// measured the font it runs in.
    static func designed(_ cell: Cell) -> Double {
        switch cell {
        case .chips: 120
        case .state: 120
        case .workers: 35
        case .age: 90
        case .health: 100
        }
    }

    /// The cells' widths as measured in the page's font (`fit`); empty until then. Set once at launch, before the page lays out, on the main thread.
    nonisolated(unsafe) private static var fitted: [Cell: Double] = [:]

    /// Sizes the cells from their widest content as measured in the page's font: each is the larger of its designed width and `measured` rounded up
    /// to the 5 rhythm, so the fonts the designed widths fit keep them and a wider font never clips a cell. The health bar is a drawn bar, not text,
    /// and keeps its width.
    public static func fit(measured: [Cell: Double]) {
        fitted = Dictionary(uniqueKeysWithValues: measured.filter { $0.key != .health }.map {
            ($0.key, max(designed($0.key), (($0.value / 5).rounded(.up)) * 5))
        })
    }
    /// The cells a narrow list gives up first to last. The state, the age and the health bar always stay.
    public static let dropOrder: [Cell] = [.chips, .workers]

    /// The width of `cells` side by side.
    public static func width(of cells: [Cell]) -> Double {
        cells.map(width(of:)).reduce(0, +) + gap * Double(max(cells.count - 1, 0))
    }

    /// The cells every row draws in a list `listWidth` wide: all of them while the worker's log keeps its floor beside them, else without the
    /// first of the drop order, then the second.
    public static func cells(listWidth: Double) -> [Cell] {
        var cells = Cell.allCases
        for cell in dropOrder {
            guard DashboardPageGeometry.workerLogWidth(listWidth: listWidth, gridWidth: width(of: cells)) < DashboardPageGeometry.workerLogFloor else {
                break
            }
            cells.removeAll { $0 == cell }
        }
        return cells
    }

    /// The cells that never drop.
    public static var floorCells: [Cell] {
        Cell.allCases.filter { !dropOrder.contains($0) }
    }
}
