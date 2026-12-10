import AppKit
import Observation
import QuestmasterCore
import SwiftUI

/// Where the figure stands beside the message field.
enum DashboardFigureLayout {
    /// The gap between the figure's slot and the field.
    static let gap = Space.item
}

/// The art the Battle Report's figure draws and the slot it stands in. A class's figure and its familiar draw at one size: the small
/// preset's pixel for a master (1 pt to an art pixel, rounded to whole backing pixels). A familiar's art is drawn at a higher resolution
/// and its figure is smaller, so at the master's pixel every familiar still stands inside the slot the masters set. The slot is measured
/// once from the bundled idle art (`TrackerAvatarSprites.restExtent`) and is the same for every class.
@MainActor
enum DashboardFigureLibrary {
    static let sizePreset = TrackerSpriteSize.small

    #if DEBUG
    /// Render previews only: a familiar's pixel as a fraction of the master's, 0.5 to draw the size it had before it matched the masters.
    static var previewFamiliarFactor: CGFloat = 1
    #endif

    static func pixelPoints(for kind: TrackerAvatarArtKind = .master, displayScale: CGFloat) -> CGFloat {
        let pixel = sizePreset.pixelPoints(for: .master, displayScale: displayScale)
        #if DEBUG
        if kind == .familiar {
            return max(1 / displayScale, (pixel * previewFamiliarFactor * displayScale).rounded() / displayScale)
        }
        #endif
        return pixel
    }

    private typealias Extents = (masters: DashboardFigureExtent?, familiars: DashboardFigureExtent?)

    /// The reach of every class's idle figure, and of every familiar's, in art pixels; measured once and kept.
    private static var measured: Extents?
    private static var isWarming = false

    private static func combine(_ pairs: [(TrackerAvatarArtKind, DashboardFigureExtent?)]) -> Extents {
        func reach(_ kind: TrackerAvatarArtKind) -> DashboardFigureExtent? {
            pairs.filter { $0.0 == kind }.compactMap(\.1).reduce(nil) { total, next in total.map { $0.union(next) } ?? next }
        }
        return (reach(.master), reach(.familiar))
    }

    /// Measures the idle art off the main thread (about 220 small PNGs), so the first show of the Battle Report finds the slot ready.
    /// A show that comes first measures it itself, with the same result.
    static func warm() {
        guard measured == nil, !isWarming else {
            return
        }
        isWarming = true
        let sources = TrackerAvatarLibrary.sprites.values.map { ($0.kind, $0.restMeasurementSource) }
        Task.detached(priority: .utility) {
            let pairs = sources.map { kind, source in
                (kind, TrackerAvatarSprites.measureRestExtent(animation: source.animation, folder: source.folder))
            }
            await MainActor.run {
                measured = measured ?? combine(pairs)
                isWarming = false
            }
        }
    }

    private static var extents: Extents {
        if let measured {
            return measured
        }
        let extents = combine(TrackerAvatarLibrary.sprites.values.map { ($0.kind, $0.restExtent) })
        measured = extents
        return extents
    }

    static func slot(displayScale: CGFloat) -> DashboardFigureSlot {
        DashboardFigureSlot.fitting(
            masters: extents.masters, masterPixel: Double(pixelPoints(displayScale: displayScale)),
            familiars: extents.familiars, familiarPixel: Double(pixelPoints(for: .familiar, displayScale: displayScale)),
            step: Double(Space.row)
        )
    }
}

/// The selected session's figure (a master's class; a worker's, its master's class's familiar), centred on its body in the slot with its
/// soles on the slot's bottom edge. It plays what the tracker's avatar plays, through the same machinery (`TrackerAvatarStage`: the
/// director, the event detector and the fidgets), fed the *selected* session's row instead of the attached one's: the steady poses, the bow
/// at a turn's end, enters and finishes, calling out, and for a master the cues of its workers' exchanges (a familiar plays none). It takes
/// no clicks, and its effects and fidgets draw past the slot unclipped. A new selection starts from that session's state of the moment,
/// never from cues that came before it. It runs only while the Battle Report shows: hiding stops the stage (no timer, no director work),
/// and showing feeds it again from the rows of that moment, so nothing that happened while hidden plays.
struct DashboardFigure: View {
    let store: DashboardStore
    let sessionID: String
    let slot: DashboardFigureSlot
    @Environment(\.pageVisibility) private var page
    @Environment(\.displayScale) private var displayScale
    @State private var stage = TrackerAvatarStage()

    private struct Feed: Equatable {
        let sessions: [TrackerSession]
        let selectedID: String
        let isShowing: Bool
    }

    var body: some View {
        let feed = Feed(sessions: store.figureSessions, selectedID: sessionID, isShowing: page.isShowing)
        TrackerAvatar(
            pose: stage.pose,
            sprites: stage.sprites,
            fidget: stage.fidget,
            beat: stage.beat,
            finish: stage.finish,
            enter: stage.enter,
            scale: DashboardFigureLibrary.pixelPoints(for: stage.sprites?.kind ?? .master, displayScale: displayScale),
            isPaused: !page.isShowing
        )
        .frame(width: slot.width, height: slot.height)
        .onChange(of: feed, initial: true) { _, feed in follow(feed) }
    }

    /// Feeds the stage while the page shows, and stops it when it hides.
    private func follow(_ feed: Feed) {
        if feed.isShowing {
            stage.observe(sessions: feed.sessions, attachedID: feed.selectedID)
        } else {
            stage.stop()
        }
    }
}

/// The detail pane's foot: the message field with the selected session's figure standing to its left. The field is as tall as the slot,
/// which the tallest idle figure sets, and the figure's soles stand on the field's bottom edge.
struct DashboardComposeRow: View {
    let store: DashboardStore
    let sessionID: String
    let chatShowsOutcome: Bool
    let binding: DashboardComposeBinding
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let slot = DashboardFigureLibrary.slot(displayScale: displayScale)
        HStack(alignment: .bottom, spacing: DashboardFigureLayout.gap) {
            if slot.width > 0 {
                // The field's own bottom inset sits under it, so the figure stands that far up from the row's bottom.
                DashboardFigure(store: store, sessionID: sessionID, slot: slot)
                    .padding(.bottom, DashboardLayout.composeBottomInset)
            }
            DashboardComposeView(
                sessionID: sessionID, chatShowsOutcome: chatShowsOutcome, binding: binding,
                fieldHeight: slot.height > 0 ? slot.height : DashboardLayout.composeHeight
            )
        }
    }
}
