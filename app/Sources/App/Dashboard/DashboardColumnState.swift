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
    /// How wide the column is drawn, which moves over `standard` on the Snappy easing when an artifact opens or closes in it; nil until the page has asked
    /// once, so the first frame uses the width the page computes (`DashboardPageGeometry.columnWidth`).
    private(set) var width: Double?
    /// The width the list leaves for the column: the larger of the old and the new while the column's width moves (`DashboardColumnWidthMotion`).
    private(set) var layoutWidth: Double?
    @ObservationIgnored private var widthMotion: DashboardColumnWidthMotion?
    @ObservationIgnored private var widthToken = 0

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
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { layoutWidth = layout }
    }

    private func placeWidth(_ value: Double, layout: Double) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            width = value
            layoutWidth = layout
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
            .offset(x: DashboardColumnMotion.offset(presence: presence, columnWidth: column?.width ?? Double(DashboardLayout.paneWidth)))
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

/// The panel's frame width: the column's drawn width while it moves, read here so only this leaf runs a body for each frame of it. Until the page has asked
/// once (`fallback`) it is the width the page computed.
struct DashboardColumnWidth: ViewModifier {
    let fallback: CGFloat
    @Environment(\.dashboardColumn) private var column

    func body(content: Content) -> some View {
        content.frame(width: column?.width.map { CGFloat($0) } ?? fallback)
    }
}
