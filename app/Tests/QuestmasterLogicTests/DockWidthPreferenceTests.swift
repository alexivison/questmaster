import Foundation
import QuestmasterCore
import Testing

struct DockWidthPreferenceTests {
    @Test static func panelsMatchTheBattleReportAndTheViewerIsAShareOfTheWindow() {
        expect(DockWidthPreference.panelWidth == DashboardPageGeometry.paneWidth, "panels are as wide as the Battle Report's right column")
        expect(DockWidthPreference.viewerWidth(fraction: nil, windowWidth: 2560) == 768, "the viewer takes 30% by default")
        expect(DockWidthPreference.viewerWidth(fraction: 0.5, windowWidth: 2560) == 1280, "the viewer takes the user's share")
        expect(DockWidthPreference.viewerWidth(fraction: 0.1, windowWidth: 2560) == 640, "the viewer is never narrower than the panels")
    }

    @Test static func clampPreservesTerminalAndDockMinimums() {
        expect(
            DockWidthPreference.clampedWidth(200, availableWidth: 1518, trackerWidth: 300) == 360,
            "dock width should clamp to the dock minimum"
        )
        expect(
            DockWidthPreference.clampedWidth(1000, availableWidth: 1518, trackerWidth: 300) == 858,
            "dock width should leave the minimum terminal width"
        )
        expect(
            DockWidthPreference.clampedWidth(640, availableWidth: 800, trackerWidth: 300) == 140,
            "dock width should degrade when the window cannot fit both minimums"
        )
    }

    @Test static func widthsRoundToWholePoints() {
        expect(
            DockWidthPreference.clampedWidth(640.5, availableWidth: 1518, trackerWidth: 300) == 641,
            "clamped dock width should round fractional resize values"
        )
    }

    @Test static func persistenceRoundTripsPositiveFractions() {
        let suiteName = "QuestmasterDockWidthPreferenceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return fail("could not create defaults suite")
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        expect(DockWidthPreference.storedFraction(in: defaults) == nil, "empty defaults should not have a dock share")
        DockWidthPreference.store(fraction: 0.35, in: defaults)
        expect(DockWidthPreference.storedFraction(in: defaults) == 0.35, "stored dock share did not round trip")
    }
}
