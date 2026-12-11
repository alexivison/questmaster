import AppKit
import Observation
import QuestmasterCore
import SwiftUI

/// The art the Battle Report's figure draws and the slot it stands in. A class's figure and its familiar draw at one size: the small
/// preset's pixel for a master (1 pt to an art pixel, rounded to whole backing pixels). A familiar's art is drawn at a higher resolution
/// and its figure is smaller. The slot is each figure's own, measured once from its idle's rest frames (`TrackerAvatarSprites.measureFigureExtent`).
/// The message field the figure stands in is one height for all of them (`fieldHeight`).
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

    /// The reach of each art set's figure over its idle and steady loops, in art pixels; measured once and kept. Observable, so a slot that
    /// asked before the measurement finished is drawn again when it has.
    @MainActor @Observable
    fileprivate final class Measurements {
        var extents: [TrackerAvatarArtKey: DashboardFigureExtent] = [:]
    }

    fileprivate static let measured = Measurements()
    private static var isWarming = false

    /// Measures every figure's frames off the main thread, once, so the first show of the Battle Report finds the slots ready. A slot asked for
    /// before it finishes is empty until it has.
    static func warm() {
        guard !isWarming else {
            return
        }
        isWarming = true
        let sources = TrackerAvatarLibrary.sprites.map { ($0.key, $0.value.figureMeasurementSource) }
        Task.detached(priority: .utility) {
            let results = sources.compactMap { key, source in
                TrackerAvatarSprites.measureFigureExtent(animation: source.animation, folder: source.folder).map { (key, $0) }
            }
            await MainActor.run {
                measured.extents.merge(results) { current, _ in current }
            }
        }
    }

    private static func extent(for key: TrackerAvatarArtKey) -> DashboardFigureExtent? {
        warm()
        #if DEBUG
        // The self-tests and render previews read the slot without waiting for the background measurement.
        if measured.extents[key] == nil, TrackerAvatarSprites.decodesOnDemandForTesting, let source = TrackerAvatarLibrary.sprites[key]?.figureMeasurementSource,
           let extent = TrackerAvatarSprites.measureFigureExtent(animation: source.animation, folder: source.folder) {
            measured.extents[key] = extent
        }
        #endif
        return measured.extents[key]
    }

    /// The slot of the figure that draws `key`'s art: its own width and height, so a class with a staff or a familiar sets the entries in by its
    /// own reach. Empty for no art.
    static func slot(for key: TrackerAvatarArtKey?, displayScale: CGFloat) -> DashboardFigureSlot {
        guard let key, let extent = extent(for: key) else {
            return DashboardFigureSlot(width: 0, height: 0)
        }
        return DashboardFigureSlot.fitting(
            extent: extent, pixel: Double(pixelPoints(for: key.kind, displayScale: displayScale)), step: Double(Space.row)
        )
    }

    private static var fieldHeights: [CGFloat: CGFloat] = [:]

    /// The message field's height: the tallest slot over every class and familiar and the padding round it, the same for every selection so the
    /// field never jumps (`DashboardComposeField.height`). Reads the extents the launch's background warm-up has measured so far (an art set not measured yet
    /// has an empty slot); held per display scale once all are.
    static func fieldHeight(displayScale: CGFloat) -> CGFloat {
        if let known = fieldHeights[displayScale] {
            return known
        }
        let slots = TrackerAvatarLibrary.sprites.keys.map { slot(for: $0, displayScale: displayScale).height }
        let height = CGFloat(DashboardComposeField.height(
            slotHeights: slots, padding: Double(DashboardLayout.composeFigurePadding), step: Double(Space.row),
            minimum: Double(DashboardLayout.composeHeight)
        ))
        // Held only once every art set is measured: the background measurement may still be running, and the view reads this again when it ends.
        if !slots.isEmpty, TrackerAvatarLibrary.sprites.keys.allSatisfy({ extent(for: $0) != nil }) {
            fieldHeights[displayScale] = height
        }
        return height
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
        .frame(width: slot.figureWidth, height: slot.height)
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
