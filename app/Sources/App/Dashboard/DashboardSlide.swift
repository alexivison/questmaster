import SwiftUI

/// Whether the Battle Report's sidebar and pane stand in place or 20 out at their edges while the page switch runs (`PageSwitchDashboard`,
/// `MainSplitView.show`). The page reads it through the `dashboardEntrance` modifier only, so a row's own body never runs for it.
@MainActor
@Observable
final class DashboardSlideState {
    /// The sidebar and the pane are in their places; false puts them `DashboardLayout.entranceDistance` out, towards their own edges.
    var isPresent = true

    /// Sets `isPresent` without an animation (a page that is hidden, or laid out before the switch starts).
    func place(present: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isPresent = present }
    }

    /// Moves the sidebar and pane to their places or out, once, on the Snappy easing over `standard` (at once under Reduce Motion).
    func slide(present: Bool) {
        withAnimation(Motion.snappyAnimation(.standard)) { isPresent = present }
    }
}

private struct DashboardSlideKey: EnvironmentKey {
    static let defaultValue: DashboardSlideState? = nil
}

extension EnvironmentValues {
    var dashboardSlide: DashboardSlideState? {
        get { self[DashboardSlideKey.self] }
        set { self[DashboardSlideKey.self] = newValue }
    }
}

/// The sidebar slides in from the left edge and the pane from the right as the page arrives: `distance` out while the switch says they are not
/// present. The page's own fade carries them in and out of sight.
private struct DashboardPageEntrance: ViewModifier {
    let edge: HorizontalEdge
    @Environment(\.dashboardSlide) private var slide

    func body(content: Content) -> some View {
        let out = slide?.isPresent == false
        content.offset(x: out ? (edge == .leading ? -DashboardLayout.entranceDistance : DashboardLayout.entranceDistance) : 0)
    }
}

extension View {
    func dashboardEntrance(from edge: HorizontalEdge) -> some View {
        modifier(DashboardPageEntrance(edge: edge))
    }
}
