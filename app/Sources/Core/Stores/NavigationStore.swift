import Foundation
import Observation

/// Observable owner of multi-pane navigation state.
///
/// Phase 0 wrapper around the pure `AppNavigationState` value-type state machine, extracted from
/// `AppDelegate` so navigation ownership lives outside the view controller. Mutating methods
/// forward to the wrapped value and return the same `NavigationOutcome` the caller acts on, so
/// existing call sites keep working unchanged. `@Observable` so SwiftUI chrome can read it directly
/// in later phases.
@Observable
public final class NavigationStore {
    public private(set) var state: AppNavigationState

    /// `opensOnDashboard`: the window's first page is the Dashboard, over the layout `state` describes.
    public init(state: AppNavigationState = AppNavigationState(), opensOnDashboard: Bool = false) {
        self.state = state
        isDashboardMode = opensOnDashboard
    }

    public var focusedRegion: FocusRegion {
        isZenMode || isDashboardMode ? .terminal : state.focusedRegion
    }

    /// Zen Mode takes the keys without disturbing the normal layout and its focus.
    public private(set) var isZenMode = false

    @discardableResult
    public func toggleZenMode(topModal: ModalKind? = nil) -> Bool {
        guard appCommandRoute(.app, topModal: topModal) == .allowed else {
            return false
        }
        // The Dashboard and Zen Mode are each a whole window of their own: one at a time.
        isDashboardMode = false
        isZenMode.toggle()
        return true
    }

    /// The Dashboard replaces the terminal column with its page and hides the tracker and the docks. Like Zen Mode it leaves the
    /// layout state alone (`state`), so leaving it restores the layout as it was; unlike Zen Mode it keeps the header. The keys
    /// are the page's, not a region's, so the regions' own keys and chords step aside as they do in Zen Mode.
    public private(set) var isDashboardMode: Bool

    /// Shows the Dashboard, or leaves it. False when a modal blocks the command.
    @discardableResult
    public func toggleDashboard(topModal: ModalKind? = nil) -> Bool {
        guard appCommandRoute(.app, topModal: topModal) == .allowed else {
            return false
        }
        isZenMode = false
        isDashboardMode.toggle()
        return true
    }

    /// Leaves the Dashboard; true when it was showing. A jump, a dock or tracker toggle or any request to focus a region ends it.
    @discardableResult
    public func hideDashboard() -> Bool {
        guard isDashboardMode else {
            return false
        }
        isDashboardMode = false
        return true
    }

    /// A modal is drawn over the panes: the keys go to it, so no region has them.
    public private(set) var isModalDrawn = false

    public func setModalDrawn(_ drawn: Bool) {
        guard isModalDrawn != drawn else {
            return
        }
        isModalDrawn = drawn
    }

    /// Whether `region` takes the keys: it's the focused region and no modal is drawn. Its focus looks (the dock's
    /// frame and tabs, the tracker's cursor) follow this, not the focused region alone.
    public func hasKeys(_ region: FocusRegion) -> Bool {
        focusedRegion == region && !isModalDrawn
    }

    /// Whether one dock panel takes the keys: the dock has them and this panel is the focused one. Only that panel's
    /// frame lifts.
    public func hasKeys(_ panel: DockPanel) -> Bool {
        hasKeys(.dock) && state.focusedDockPanel == panel
    }

    public var focusedDockPanel: DockPanel {
        state.focusedDockPanel
    }

    /// What the chord that focuses `panel` does inside dock routing. The dock handles it only while it has the keys
    /// (`hasKeys`) and both panels show. `commandChordRoute` gives an open modal first refusal before this route;
    /// anywhere else the chord goes on to the focused responder, including Ghostty's ⇧⌘J binding.
    public func dockPanelKeyRoute(_ panel: DockPanel, panels: DockPanels) -> DockPanelKeyRoute {
        guard hasKeys(.dock), panels.top, panels.bottom else {
            return .passThrough
        }
        return state.focusedDockPanel == panel ? .alreadyFocused : .focus
    }

    /// The modal owns every navigation chord while it is drawn; otherwise H/L focus shell regions and J/K retain
    /// their two-panel dock scope, passing through to the terminal everywhere else.
    public func commandChordRoute(_ direction: NavigationDirection, panels: DockPanels) -> CommandChordRoute {
        guard !isModalDrawn else {
            return .modal
        }
        guard !isZenMode else {
            return .passThrough
        }
        if isDashboardMode {
            return .dashboard
        }
        switch direction {
        case .left, .right:
            return .shell
        case .up:
            return dockRoute(.top, panels: panels)
        case .down:
            return dockRoute(.bottom, panels: panels)
        }
    }

    /// Routes menu commands through modal ownership before blocking other app commands. Text editing and Quit stay available.
    public func appCommandRoute(_ kind: AppCommandKind, topModal: ModalKind? = nil) -> AppCommandRoute {
        switch kind {
        case .textEditing, .quit:
            return .allowed
        case .globalModal(let command):
            switch ModalCommandRouting.route(command, top: topModal) {
            case .allowed: return .allowed
            case .child: return .child
            case .ignored: return .blockedByModal
            }
        case .app, .shellChrome:
            guard !isModalDrawn, topModal == nil else {
                return .blockedByModal
            }
            return kind == .shellChrome && isZenMode ? .blockedByZenMode : .allowed
        }
    }

    private func dockRoute(_ panel: DockPanel, panels: DockPanels) -> CommandChordRoute {
        switch dockPanelKeyRoute(panel, panels: panels) {
        case .passThrough:
            return .passThrough
        case .alreadyFocused:
            return .dock(.alreadyFocused)
        case .focus:
            return .dock(.focus)
        }
    }

    public var trackerVisible: Bool {
        state.trackerVisible
    }

    public var dockVisible: Bool {
        state.dockVisible
    }

    @discardableResult
    public func focus(_ region: FocusRegion) -> NavigationOutcome {
        guard !isZenMode else {
            return region == .terminal ? .focused(.terminal) : .unchanged
        }
        // The page keeps the keys until the user leaves it (a jump, Esc, the toggle, a chord that asks for a session). The terminal
        // asks for focus by itself, on a click in its bounds under the page or after a session attaches; that must not close it.
        if isDashboardMode {
            return region == .terminal ? .focused(.terminal) : .unchanged
        }
        return mutate { $0.focus(region) }
    }

    @discardableResult
    public func toggleTracker() -> NavigationOutcome {
        // The page hides the tracker, which comes back with the terminal view; the chord is the sidebar's there (`PageChordPolicy`).
        guard !isDashboardMode else {
            return .unchanged
        }
        return mutate { $0.toggleTracker() }
    }

    @discardableResult
    public func focusDockPanel(_ panel: DockPanel) -> NavigationOutcome {
        guard !isZenMode else {
            return .unchanged
        }
        hideDashboard()
        return mutate { $0.focusDockPanel(panel) }
    }

    @discardableResult
    public func showDockPreservingFocus() -> NavigationOutcome {
        mutate { $0.showDockPreservingFocus() }
    }

    @discardableResult
    public func settleDock(_ panels: DockPanels) -> NavigationOutcome {
        mutate { $0.settleDock(panels) }
    }

    @discardableResult
    public func directionalRegionFocus(_ direction: NavigationDirection) -> NavigationOutcome {
        guard !isZenMode, !isDashboardMode else {
            return .unchanged
        }
        return mutate { $0.directionalRegionFocus(direction) }
    }

    @discardableResult
    public func nativeControl(_ direction: NavigationDirection) -> NavigationOutcome {
        guard !isDashboardMode else {
            return .unchanged
        }
        return mutate { $0.nativeControl(direction) }
    }

    /// Mutates the wrapped state via a local copy and assigns it back, so the `@Observable`
    /// change is triggered by a property *assignment* (in-place mutation of a value-type stored
    /// property is not reliably observed). Keeps SwiftUI consumers correct in later phases.
    @discardableResult
    private func mutate(_ body: (inout AppNavigationState) -> NavigationOutcome) -> NavigationOutcome {
        var newState = state
        let outcome = body(&newState)
        state = newState
        return outcome
    }
}
