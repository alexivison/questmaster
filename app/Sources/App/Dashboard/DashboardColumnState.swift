import QuestmasterCore
import SwiftUI

/// One of the Battle Report's columns coming and going: the right column, the terminal or the sidebar (`DashboardColumnMotion` decides; this runs it).
/// The column fades in and slides in from its edge over `standard`, as the dock does in the terminal view, and out again.
///
/// `layoutOpen` and `isArriving` are read by the page, which re-lays out when they change, at the ends of a step. `presence` is read by leaf modifiers
/// only, so nothing else runs a body for it.
@MainActor
@Observable
final class DashboardPresenceState {
    /// Whether the column is on the page: from the start of its opening to the end of its closing.
    private(set) var layoutOpen: Bool
    /// The column is on its way in.
    private(set) var isArriving = false
    /// How far in the column is: 0 gone, 1 in place.
    private(set) var presence: Double
    @ObservationIgnored private var motion: DashboardColumnMotion
    /// The step that is running; a landing for an older one does nothing.
    @ObservationIgnored private var token = 0

    init(open: Bool = true) {
        motion = DashboardColumnMotion(open: open)
        layoutOpen = open
        presence = open ? 1 : 0
    }

    /// The column should now be `open`. `animated` is false while the page is not on screen. A closing column that `staysPut` keeps its place for the
    /// step and then goes at once (`DashboardColumnPassage.leaveUnderTerminal`).
    func request(open: Bool, animated: Bool, staysPut: Bool = false) {
        switch motion.request(open: open, animated: animated, reduceMotion: Motion.reducesMotion()) {
        case .unchanged:
            return
        case .snap:
            token += 1
            settle()
        case .animate:
            token += 1
            let step = token
            withoutAnimation {
                layoutOpen = motion.layoutOpen
                isArriving = open
            }
            if !staysPut {
                withAnimation(Motion.animation(.standard)) { presence = open ? 1 : 0 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(.standard)) { [weak self] in
                guard let self, self.token == step else {
                    return
                }
                self.motion.finished()
                self.settle()
            }
        }
    }

    /// At rest where the motion says, never on the step's easing.
    private func settle() {
        withoutAnimation {
            layoutOpen = motion.layoutOpen
            isArriving = false
            presence = motion.target ? 1 : 0
        }
    }
}

/// How wide the right column is drawn, which moves over `standard` on the Snappy easing when an artifact opens or closes in it.
@MainActor
@Observable
final class DashboardColumnState {
    /// Nil until the page has asked once, so the first frame uses the width the page computes (`DashboardPagePlan.columnWidth`).
    private(set) var width: Double?
    /// The width the list leaves for the column: the larger of the old and the new while the column's width moves (`DashboardColumnWidthMotion`).
    private(set) var layoutWidth: Double?
    @ObservationIgnored private var widthMotion: DashboardColumnWidthMotion?
    @ObservationIgnored private var widthToken = 0

    /// The column should now be `width` wide. `animated` is true only for an artifact opening or closing in an open column on a page that shows.
    func request(width target: Double, animated: Bool) {
        guard var motion = widthMotion else {
            widthMotion = DashboardColumnWidthMotion(width: target)
            placeWidth(target, layout: target)
            return
        }
        let step = motion.request(width: target, animated: animated, reduceMotion: Motion.reducesMotion())
        widthMotion = motion
        switch step {
        case .unchanged:
            return
        case .snap:
            widthToken += 1
            placeWidth(target, layout: motion.layoutWidth)
        case .animate:
            widthToken += 1
            let token = widthToken
            placeLayoutWidth(motion.layoutWidth)
            withAnimation(Motion.snappyAnimation(.standard)) { width = target }
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(.standard)) { [weak self] in
                guard let self, self.widthToken == token, var motion = self.widthMotion else {
                    return
                }
                motion.finished()
                self.widthMotion = motion
                self.placeWidth(target, layout: motion.layoutWidth)
            }
        }
    }

    /// Only the list's room, so a width already moving is not cut short.
    private func placeLayoutWidth(_ layout: Double) {
        withoutAnimation { layoutWidth = layout }
    }

    private func placeWidth(_ value: Double, layout: Double) {
        withoutAnimation {
            width = value
            layoutWidth = layout
        }
    }
}

@MainActor
private func withoutAnimation(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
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

/// A column at its place: pushed out to its own edge by how far out it stands, and as faded as it is out.
private struct DashboardColumnSlot: ViewModifier {
    let state: DashboardPresenceState
    let edge: HorizontalEdge
    /// How far it travels.
    let distance: CGFloat

    func body(content: Content) -> some View {
        let out = CGFloat(DashboardColumnMotion.offset(presence: state.presence, columnWidth: Double(distance)))
        content
            .offset(x: edge == .leading ? -out : out)
            .opacity(state.presence)
    }
}

/// The list's shift from its slot. Animatable by the presence alone: the slot itself changes at once, so the two never have to land in one update.
private struct DashboardListShift: ViewModifier, Animatable {
    var presence: Double
    let sidebarShown: Bool

    nonisolated var animatableData: Double {
        get { presence }
        set { presence = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(x: CGFloat(DashboardSidebarMotion.listShift(presence: presence, sidebarShown: sidebarShown)))
    }
}

/// Reads the sidebar's presence, so only this leaf runs a body for it.
private struct DashboardListSlot: ViewModifier {
    let sidebar: DashboardPresenceState
    let sidebarShown: Bool
    let slotWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(DashboardListShift(presence: sidebar.presence, sidebarShown: sidebarShown))
            .frame(width: slotWidth, alignment: .leading)
            // Cut at the slot's far edge only: the list may stand over the sidebar's room while the sidebar moves.
            .padding(.leading, CGFloat(DashboardSidebarMotion.room))
            .clipped()
            .padding(.leading, -CGFloat(DashboardSidebarMotion.room))
    }
}

extension View {
    /// The right column's panel comes and goes with its state: it slides in from its edge and fades in. The slot clips it to the column, widened
    /// by the panel's shadow (`Elevation.modal.bleed`) above, below and at the leading side, so the shadow is not cut into a square in the
    /// scooped corners, and at the trailing side by the page's inset only, so a sliding panel never shows past the window's edge.
    func dashboardColumnMotion(_ state: DashboardPresenceState, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            modifier(DashboardColumnSlot(state: state, edge: .trailing, distance: width))
        }
        .mask {
            Rectangle()
                .padding(.top, -Elevation.modal.bleed)
                .padding(.bottom, -Elevation.modal.bleed)
                .padding(.leading, -Elevation.modal.bleed)
                .padding(.trailing, -DashboardLayout.inset)
        }
    }

    /// The terminal comes and goes as the right column does, clipped to its slot and the gap after it. A plain clip: a mask would have the live terminal
    /// composed off screen for every frame it draws.
    func dashboardTerminalMotion(_ state: DashboardPresenceState, width: CGFloat) -> some View {
        modifier(DashboardColumnSlot(state: state, edge: .trailing, distance: width + DashboardLayout.columnGap))
            .padding(.trailing, DashboardLayout.columnGap)
            .clipped()
            .padding(.trailing, -DashboardLayout.columnGap)
    }

    /// The sidebar slides out past the page's left edge, and the list travels with it (`dashboardListMotion`).
    func dashboardSidebarMotion(_ state: DashboardPresenceState) -> some View {
        modifier(DashboardColumnSlot(state: state, edge: .leading, distance: CGFloat(DashboardSidebarMotion.room)))
    }

    func dashboardListMotion(sidebar: DashboardPresenceState, sidebarShown: Bool, slotWidth: CGFloat) -> some View {
        modifier(DashboardListSlot(sidebar: sidebar, sidebarShown: sidebarShown, slotWidth: slotWidth))
    }
}

/// The panel's frame width: the column's drawn width while it moves, read here so only this leaf runs a body for each frame of it. Until the page has asked
/// once (`fallback`) it is the width the page computed.
struct DashboardColumnWidth: ViewModifier {
    let fallback: CGFloat
    @Environment(\.dashboardColumn) private var column

    func body(content: Content) -> some View {
        content.frame(width: column?.width.map { CGFloat($0) } ?? fallback)
    }
}
