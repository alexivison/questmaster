import AppKit
import QuestmasterCore
import SwiftUI

/// Sizes the Battle Report's fixed widths from the font the app runs in, which follows the terminal's (`AppFonts`). The Item Section's cells were drawn
/// in JetBrains Mono; a machine without it falls back to the system mono, whose glyphs are wider, so a width fixed from one font clips in the other.
/// Each text cell takes its widest realistic content as measured here (Core's `DashboardGrid.fit`), which gives the designed 150 in JetBrains Mono
/// and never clips another font. Run once at launch, before the page first lays out.
@MainActor
enum DashboardFontFit {
    static func apply() {
        DashboardGrid.fit(measured: measuredCells())
    }

    private static func width<V: View>(of view: V) -> Double {
        Double(NSHostingView(rootView: view).fittingSize.width)
    }

    /// The widest realistic content of each text cell: `[Working](00h00m)` and `2d 23h 59m` with its clock.
    private static func measuredCells() -> [DashboardGrid.Cell: Double] {
        let font = AppFonts.dashboardChat
        let working = width(of: DashboardBracketTag(label: "Working", color: AppPalette.text, font: font))
            + width(of: Text("(00h00m)").font(font.swiftUI))
        let age = width(of: DashboardAgeClock(createdAt: Date(timeIntervalSinceNow: -(2 * 86_400 + 23 * 3_600 + 59 * 60 + 30))))
        return [.state: working, .age: age]
    }
}
