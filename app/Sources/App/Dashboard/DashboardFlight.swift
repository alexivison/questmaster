import AppKit
import QuestmasterCore
import SwiftUI

/// What the Battle Report page holds back while the page switch runs (`PageFlightBridge`, `MainSplitView.show`): the portraits and group panels of the
/// rows whose layers are flying (the layers draw them, so the page's own would show twice at the landing), and whether the sidebar and the pane
/// stand in place or 20 out at their edges. Rows read it through leaf views only, so a row's own body, and its `Equatable` check, never run for it.
@MainActor
@Observable
final class DashboardFlightState {
    /// The sessions whose row portrait and panel the page does not draw until the flight lands.
    var held: Set<String> = []
    /// The sidebar and the pane are in their places; false puts them `PageEntrance.distance` out, towards their own edges.
    var isPresent = true

    /// Sets `isPresent` without an animation (a page that is hidden, or laid out before it takes off).
    func place(present: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isPresent = present }
    }

    /// Moves the sidebar and pane to their places or out, once, on the flight easing over `standard` (at once under Reduce Motion).
    func slide(present: Bool) {
        withAnimation(Motion.flightAnimation(.standard)) { isPresent = present }
    }
}

private struct DashboardFlightKey: EnvironmentKey {
    static let defaultValue: DashboardFlightState? = nil
}

extension EnvironmentValues {
    var dashboardFlight: DashboardFlightState? {
        get { self[DashboardFlightKey.self] }
        set { self[DashboardFlightKey.self] = newValue }
    }
}

/// A part of a row the flight draws itself: invisible while its session is held. A leaf of its own so only this body runs when the hold changes.
struct DashboardFlightHeld<Content: View>: View {
    let sessionID: String
    @ViewBuilder let content: Content
    @Environment(\.dashboardFlight) private var flight

    var body: some View {
        content.opacity(flight?.held.contains(sessionID) == true ? 0 : 1)
    }
}

/// The sidebar slides in from the left edge and the pane from the right as the page arrives: `distance` out while the flight says they are not
/// present. The page's own fade carries them in and out of sight.
private struct DashboardPageEntrance: ViewModifier {
    let edge: HorizontalEdge
    @Environment(\.dashboardFlight) private var flight

    func body(content: Content) -> some View {
        let out = flight?.isPresent == false
        content.offset(x: out ? (edge == .leading ? -DashboardLayout.entranceDistance : DashboardLayout.entranceDistance) : 0)
    }
}

extension View {
    func dashboardEntrance(from edge: HorizontalEdge) -> some View {
        modifier(DashboardPageEntrance(edge: edge))
    }
}
