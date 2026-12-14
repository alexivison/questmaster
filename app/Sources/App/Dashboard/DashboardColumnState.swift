import QuestmasterCore
import SwiftUI

/// The Battle Report's right column coming and going (`DashboardColumnMotion` decides; this runs it). The column fades in and slides in from its
/// edge over `standard`, as the dock does in the terminal view, and out again; the list and the sidebar take its room at the start of an opening and give
/// it back at the end of a closing (`layoutOpen`), so only the column moves.
///
/// `layoutOpen` is read by the page, which re-lays out when it changes, once at each end. `presence` changes every frame while the column moves and is
/// read by the column's own leaf modifier only (`dashboardColumnMotion()`), so nothing else runs a body for it.
@MainActor
@Observable
final class DashboardColumnState {
    /// Whether the list and sidebar stand as with the column open.
    private(set) var layoutOpen: Bool
    /// How far in the column is: 0 gone, 1 in place.
    private(set) var presence: Double
    @ObservationIgnored private var motion: DashboardColumnMotion
    /// The step that is running; a landing for an older one does nothing.
    @ObservationIgnored private var token = 0
    /// A step is running.
    var isRunning: Bool { motion.isRunning }

    init(open: Bool = true) {
        motion = DashboardColumnMotion(open: open)
        layoutOpen = open
        presence = open ? 1 : 0
    }

    /// The column should now be `open`. `animated` is false while the page is not on screen.
    func request(open: Bool, animated: Bool) {
        let step = motion.request(open: open, animated: animated, reduceMotion: Motion.reducesMotion())
        switch step {
        case .unchanged:
            return
        case .snap:
            token += 1
            apply(layoutOpen: motion.layoutOpen)
            place(presence: open ? 1 : 0)
        case .animate:
            token += 1
            let step = token
            apply(layoutOpen: motion.layoutOpen)
            withAnimation(Motion.animation(.standard)) { presence = open ? 1 : 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(.standard)) { [weak self] in
                guard let self, self.token == step else {
                    return
                }
                self.motion.finished()
                self.apply(layoutOpen: self.motion.layoutOpen)
            }
        }
    }

    /// The room changes at once, never on the step's easing.
    private func apply(layoutOpen open: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { layoutOpen = open }
    }

    private func place(presence value: Double) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { presence = value }
    }
}

private struct DashboardColumnStateKey: EnvironmentKey {
    static let defaultValue: DashboardColumnState? = nil
}

extension EnvironmentValues {
    var dashboardColumn: DashboardColumnState? {
        get { self[DashboardColumnStateKey.self] }
        set { self[DashboardColumnStateKey.self] = newValue }
    }
}

/// The column's panel at its place: pushed out to its own edge by how far out it stands, and as faded as it is out.
private struct DashboardColumnSlot: ViewModifier {
    @Environment(\.dashboardColumn) private var column

    func body(content: Content) -> some View {
        let presence = column?.presence ?? 1
        content
            .offset(x: DashboardColumnMotion.offset(presence: presence, columnWidth: DashboardLayout.paneWidth))
            .opacity(presence)
    }
}

extension View {
    /// The column's panel comes and goes with the column's state: it slides in from its edge and fades in. The slot clips it to the column, widened
    /// by the panel's shadow (`Elevation.modal.bleed`) above, below and at the leading side, so the shadow is not cut into a square in the
    /// scooped corners, and at the trailing side by the page's inset only, so a sliding panel never shows past the window's edge.
    func dashboardColumnMotion() -> some View {
        ZStack(alignment: .topLeading) {
            modifier(DashboardColumnSlot())
        }
        .mask {
            Rectangle()
                .padding(.top, -Elevation.modal.bleed)
                .padding(.bottom, -Elevation.modal.bleed)
                .padding(.leading, -Elevation.modal.bleed)
                .padding(.trailing, -DashboardLayout.inset)
        }
    }
}
