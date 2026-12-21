import Foundation

/// A kind of content a Battle Report group card can draw under its master's row, and the View menu's rows (decided 2026-12-21, the user: a menu of tick rows, one per
/// kind, since more kinds are expected). The set of kinds the list shows is a `Set<DashboardCardContent>`, all of them by default. A kind that is not in the set lays the card
/// out as if the group had none of it (`DashboardGroupColumns` reads the set), and the card's height signature and the narrow list's count chips follow. The detail pane
/// is not affected.
///
/// Adding a kind is one new case here, its card rule in `DashboardGroupColumns` and a drawing for its `iconName`.
public enum DashboardCardContent: String, CaseIterable, Hashable, Sendable {
    case pullRequests
    case artifacts

    /// Every kind: what the list shows until the user hides one.
    public static let all = Set(allCases)

    /// The menu row's label.
    public var title: String {
        switch self {
        case .pullRequests: "Pull requests"
        case .artifacts: "Artifacts"
        }
    }

    /// The row's icon, an `AppIcon` file name (the App draws it; Core only names it, as `TrackerCast.iconName` does): the Watcher's eye for pull requests, the
    /// Artifacts button's bedroll pack for artifacts.
    public var iconName: String {
        switch self {
        case .pullRequests: "watcher-eye"
        case .artifacts: "artifacts-bedroll-pack"
        }
    }
}

/// Which card content the list shows, kept across launches. The choice is app-wide, like the Worker Log's Full transcript (`WorkerLogTranscriptPreference`). What is kept is the
/// set the user **hid**, so a kind added later shows until the user hides it, and a fresh install shows every kind.
public enum DashboardCardContentPreference {
    public static let hiddenKey = "Questmaster.DashboardCardContentHidden"

    public static func load(in defaults: UserDefaults = .standard) -> Set<DashboardCardContent> {
        let hidden = Set((defaults.stringArray(forKey: hiddenKey) ?? []).compactMap(DashboardCardContent.init(rawValue:)))
        return DashboardCardContent.all.subtracting(hidden)
    }

    public static func save(_ shown: Set<DashboardCardContent>, in defaults: UserDefaults = .standard) {
        let hidden = DashboardCardContent.all.subtracting(shown)
        defaults.set(DashboardCardContent.allCases.filter(hidden.contains).map(\.rawValue), forKey: hiddenKey)
    }
}
