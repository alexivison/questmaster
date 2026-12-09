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
    @ObservationIgnored private var showObservers: [ObjectIdentifier: () -> Void] = [:]

    public init(isShowing: Bool) {
        self.isShowing = isShowing
    }

    /// Sets the flag. Observers of a page that starts to show run synchronously, after the flag changed and before this returns, so a
    /// view that held its work catches up before the page's first frame.
    public func setShowing(_ showing: Bool) {
        guard showing != isShowing else {
            return
        }
        isShowing = showing
        guard showing else {
            return
        }
        for block in Array(showObservers.values) {
            block()
        }
    }

    /// Runs `block` each time the page starts to show. The token unsubscribes on `cancel()` or when it is released.
    public func onShow(_ block: @escaping () -> Void) -> PageVisibilityObservation {
        let token = PageVisibilityObservation(page: self)
        showObservers[ObjectIdentifier(token)] = block
        return token
    }

    fileprivate func removeObserver(_ token: PageVisibilityObservation) {
        showObservers.removeValue(forKey: ObjectIdentifier(token))
    }
}

public final class PageVisibilityObservation {
    private weak var page: PageVisibility?

    fileprivate init(page: PageVisibility) {
        self.page = page
    }

    public func cancel() {
        page?.removeObserver(self)
        page = nil
    }

    deinit {
        cancel()
    }
}

/// Which page shows: one flag per page, set only through `show(_:)`, the single place a page switch goes through
/// (`MainSplitView.show`).
public final class ShellPages {
    public let terminal = PageVisibility(isShowing: true)
    public let dashboard = PageVisibility(isShowing: false)

    public init() {}

    /// The page that leaves goes quiet first, so the page that starts to show catches up with the other already held.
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

    /// Whether a dock panel's store reads. The tracker, the Worker Log and the Watcher sit under the Battle Report, so while it
    /// shows they read nothing; each pulls again, from the cursors it kept, once the terminal page shows.
    public func dockReads(panelOpen: Bool) -> Bool {
        panelOpen && terminal.isShowing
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
