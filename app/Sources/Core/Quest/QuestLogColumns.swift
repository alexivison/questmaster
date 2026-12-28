import Foundation

/// The Quest Log's columns: the projects at the Dashboard sidebar's width, then the list and the page sharing the rest
/// one to two, the list never under `minListWidth`.
public struct QuestLogColumns: Equatable {
    public static let sidebarWidth = DashboardPageGeometry.sidebarWidth
    public static let minListWidth = 280.0
    /// The list's width sits on this grid.
    static let grid = 5.0

    public let listWidth: Double
    public let pageWidth: Double

    /// `inset` at the sheet's two edges and `gap` between the columns.
    public init(sheetWidth: Double, inset: Double, gap: Double) {
        let shared = sheetWidth - 2 * inset - Self.sidebarWidth - 2 * gap
        listWidth = max(Self.minListWidth, (shared / 3 / Self.grid).rounded() * Self.grid)
        pageWidth = shared - listWidth
    }
}
