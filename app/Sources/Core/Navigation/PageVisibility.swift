import Foundation
import Observation

/// The full-window pages the shell switches between. Both pages' views stay alive; only one shows.
public enum ShellPage: Equatable {
    case terminal
    case dashboard
}

/// Whether one full-window page shows. A hidden `NSHostingView` keeps updating when state it observes changes and its views never get
/// `onDisappear`, so a page's views that do recurring or per-push work follow this flag instead of their own appearance.
@Observable
public final class PageVisibility {
    /// For a view built outside the shell (a preview, a fixture): it always shows.
    public static let alwaysShowing = PageVisibility(isShowing: true)

    public private(set) var isShowing: Bool

    public init(isShowing: Bool) {
        self.isShowing = isShowing
    }

    public func setShowing(_ showing: Bool) {
        if showing != isShowing {
            isShowing = showing
        }
    }
}

/// Which page shows: one flag per page, set only through `show(_:)`, the single place a page switch goes through
/// (`MainSplitView.show`).
public final class ShellPages {
    public let terminal = PageVisibility(isShowing: true)
    public let dashboard = PageVisibility(isShowing: false)

    public init() {}

    /// The page that leaves goes quiet first.
    public func show(_ page: ShellPage) {
        switch page {
        case .terminal:
            dashboard.setShowing(false)
            terminal.setShowing(true)
        case .dashboard:
            terminal.setShowing(false)
            dashboard.setShowing(true)
        }
    }
}

/// When a view on a page holds the shared clock: while it is on screen, wants a clock and its page shows. A hidden page's views are
/// still on screen as far as SwiftUI knows, so appearance alone would keep the clock running for a page nobody sees.
public struct ClockSubscriptionGate: Equatable {
    public enum Change: Equatable {
        case subscribe
        case unsubscribe
    }

    public private(set) var isSubscribed = false

    public init() {}

    /// The change to make to the clock's subscription now, or nil when it already matches.
    public mutating func update(wantsClock: Bool, onScreen: Bool, pageShows: Bool) -> Change? {
        let shouldSubscribe = wantsClock && onScreen && pageShows
        guard shouldSubscribe != isSubscribed else {
            return nil
        }
        isSubscribed = shouldSubscribe
        return shouldSubscribe ? .subscribe : .unsubscribe
    }
}
