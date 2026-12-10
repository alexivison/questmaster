import Foundation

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
        switch cell {
        case .chips: 130
        case .state: 140
        case .workers: 30
        case .age: 80
        case .health: 100
        }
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
