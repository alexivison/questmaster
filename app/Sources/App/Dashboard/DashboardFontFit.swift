import AppKit
import QuestmasterCore
import SwiftUI

/// Sizes the Battle Report's fixed widths from the font the app runs in, which follows the terminal's (`AppFonts`). The grid's cells and the
/// worker plate were drawn in JetBrains Mono; a machine without it falls back to the system mono, whose glyphs are wider, so a width fixed
/// from one font clips in the other. Each cell takes its widest realistic content as measured here, rounded up to the 5 rhythm (Core's
/// `DashboardGrid.fit`), which gives the designed widths in JetBrains Mono and never clips another font; the plate grows only when its title
/// strip cannot hold a 16-rune title (`DashboardPageGeometry.fitPlate`). Run once at launch, before the page first lays out.
@MainActor
enum DashboardFontFit {
    static func apply() {
        DashboardGrid.fit(measured: measuredCells())
        DashboardPageGeometry.fitPlate(shortfall: plateShortfall())
    }

    private static func width<V: View>(of view: V) -> Double {
        Double(NSHostingView(rootView: view).fittingSize.width)
    }

    /// The widest realistic content of each cell: the four pull request kinds at one digit, `[Working](00h00m)`, a two-digit worker count and
    /// `2d 23h 59m`.
    private static func measuredCells() -> [DashboardGrid.Cell: Double] {
        let font = AppFonts.dashboardChat
        let working = width(of: DashboardBracketTag(label: "Working", color: AppPalette.text, font: font))
            + width(of: Text("(00h00m)").font(font.swiftUI))
        let age = width(of: DashboardAgeClock(createdAt: Date(timeIntervalSinceNow: -(2 * 86_400 + 23 * 3_600 + 59 * 60 + 30))))
        return [
            .chips: width(of: DashboardPullRequestChipsView(chips: DashboardPullRequestChips(open: 1, draft: 1, conflicts: 1, merged: 1))),
            .state: working,
            .workers: width(of: DashboardWorkerCount(count: 99)),
            .age: age,
        ]
    }

    /// How far a 16-rune title at its widest glyph overruns the designed plate's strip beside a running turn's time; negative when it fits.
    private static func plateShortfall() -> Double {
        let layout = TrackerPlateTextLayout(
            titleX: DashboardRowPlateDesign.textLeft,
            rightEdge: CGFloat(DashboardPageGeometry.workerPlateDesigned) - DashboardRowPlateDesign.svgTextRightInset,
            titleBaseline: DashboardRowPlateDesign.textBaseline,
            timeBaseline: DashboardRowPlateDesign.textBaseline
        )
        let title = String(repeating: "W", count: 16)
        let needed = (title as NSString).size(withAttributes: [.font: AppFonts.trackerTitle]).width
        return Double(needed - layout.titleWidth(time: "00h00m"))
    }
}
