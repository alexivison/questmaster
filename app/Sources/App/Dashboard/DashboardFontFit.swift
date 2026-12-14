import AppKit
import QuestmasterCore
import SwiftUI

/// Sizes the Battle Report's fixed widths from the font the app runs in, which follows the terminal's (`AppFonts`). The Item Section's cells were drawn
/// in JetBrains Mono; a machine without it falls back to the system mono, whose glyphs are wider, so a width fixed from one font clips in the other.
/// The age cell takes its widest realistic pill as measured here (Core's `DashboardGrid.fit`), which gives the designed 150 in JetBrains Mono
/// and never clips another font; the project cell cuts a long name instead. Run once at launch, before the page first lays out.
@MainActor
enum DashboardFontFit {
    static func apply() {
        DashboardGrid.fit(measured: measuredCells())
    }

    private static func width<V: View>(of view: V) -> Double {
        Double(NSHostingView(rootView: view).fittingSize.width)
    }

    /// The widest realistic content of the age cell: the pill with `2d 23h 59m`.
    private static func measuredCells() -> [DashboardGrid.Cell: Double] {
        [.age: width(of: DashboardAgePill(createdAt: Date(timeIntervalSinceNow: -(2 * 86_400 + 23 * 3_600 + 59 * 60 + 30))))]
    }
}
