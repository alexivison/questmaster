import Foundation

/// The dock's width: the panels' is fixed, the artifact viewer's a share of the window, the user's to resize.
public enum DockWidthPreference {
    public static let defaultsKey = "Questmaster.DockWidthFraction"
    /// The artifact viewer's share of the window until the user resizes it.
    public static let viewerFraction = 0.30
    /// Watcher, the artifact list and the Worker Log: the width of the Battle Report's right column, so the two views' docks match.
    public static let panelWidth = DashboardPageGeometry.paneWidth
    public static let minWidth = 360.0
    /// One press of the widen/narrow command, as a share of the window.
    public static let resizeStep = 0.05
    public static let minTerminalWidth = 360.0

    /// The viewer is never narrower than the panels, so opening an artifact never shrinks the dock.
    public static func viewerWidth(fraction: Double?, windowWidth: Double) -> Double {
        max(panelWidth, windowWidth * (fraction ?? viewerFraction))
    }

    public static func clampedWidth(_ proposedWidth: Double, availableWidth: Double, trackerWidth: Double) -> Double {
        let maxWidth = max(0, availableWidth - trackerWidth - minTerminalWidth)
        guard maxWidth >= minWidth else {
            return roundedWidth(maxWidth)
        }
        return roundedWidth(min(max(proposedWidth, minWidth), maxWidth))
    }

    public static func storedFraction(in defaults: UserDefaults = .standard) -> Double? {
        let value = defaults.double(forKey: defaultsKey)
        return value > 0 ? value : nil
    }

    public static func store(fraction: Double, in defaults: UserDefaults = .standard) {
        defaults.set(fraction, forKey: defaultsKey)
    }

    private static func roundedWidth(_ width: Double) -> Double {
        width.rounded()
    }
}
