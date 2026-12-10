import AppKit
import Observation
import QuestmasterCore
import SwiftUI

/// Where the figure stands beside the message field.
enum DashboardFigureLayout {
    /// The gap between the figure's slot and the field.
    static let gap = Space.item
}

/// The art the Battle Report's figure draws and the slot it stands in. The figure is the small preset's size, the same pair of pixels the
/// attached sprite takes when the user picks Small (a master 1 pt to an art pixel, a familiar half of that), rounded to whole backing
/// pixels. The slot is measured once from the bundled idle art (`TrackerAvatarSprites.restExtent`) and is the same for every class.
@MainActor
enum DashboardFigureLibrary {
    static let sizePreset = TrackerSpriteSize.small

    static func pixelPoints(for kind: TrackerAvatarArtKind, displayScale: CGFloat) -> CGFloat {
        sizePreset.pixelPoints(for: kind == .master ? .master : .worker, displayScale: displayScale)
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
            masters: extents.masters, masterPixel: Double(pixelPoints(for: .master, displayScale: displayScale)),
            familiars: extents.familiars, familiarPixel: Double(pixelPoints(for: .familiar, displayScale: displayScale)),
            step: Double(Space.row)
        )
    }
}

/// The figure's art and idle fidgets. Idle only: the breathing and blink are the view's, the fidgets come from the class's file on the
/// same Core clock the tracker's avatar uses, and there are no cues. A new selection swaps the sprites in place; the frames are the
/// tracker's (`TrackerAvatarLibrary.sprites`, one decode cache), so a class decodes once, not per selection. While inactive (the page
/// hidden) there is no timer.
@MainActor
@Observable
final class DashboardFigureStage {
    /// The selected session's sprites, while its art has any.
    private(set) var sprites: TrackerAvatarSprites?
    /// The idle fidget's art on screen, while it plays.
    private(set) var fidget: TrackerAvatarFidgetArt?

    @ObservationIgnored private var art: TrackerAvatarArtKey?
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var fidgets = DashboardFigureStage.noFidgets()
    @ObservationIgnored private var wakeTimer: Timer?
    @ObservationIgnored private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.clock = clock
    }

    /// Shows the art of `key`, or nothing for nil. The same art again changes nothing, so moving between two masters of one class keeps
    /// the fidget under way.
    func select(_ key: TrackerAvatarArtKey?) {
        guard key != art else {
            return
        }
        art = key
        sprites = key.flatMap { TrackerAvatarLibrary.sprites[$0] }
        restart()
    }

    /// Runs the fidget clock while `active`, and stops it otherwise. Showing again starts a fresh gap rather than a fidget that fell due
    /// while the page was hidden.
    func setActive(_ active: Bool) {
        guard active != isActive else {
            return
        }
        isActive = active
        restart()
    }

    var hasTimer: Bool { wakeTimer != nil }

    private func restart() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        let available = sprites?.availableFidgets ?? []
        fidgets = TrackerAvatarFidgets(available: available, reducesMotion: Motion.reducesMotion(), random: SystemRandomNumberGenerator())
        setFidget(nil)
        // Art with no fidget (a familiar's) has nothing to wake for: the Core clock would still tick a gap at a time.
        if isActive, !available.isEmpty {
            refresh()
        }
    }

    private func refresh() {
        let frame = fidgets.frame(pose: sprites == nil ? nil : .idle, at: clock())
        setFidget(frame.art)
        guard let change = frame.nextChange else {
            return
        }
        wakeTimer = Timer.scheduledTimer(withTimeInterval: max(0, change - clock()), repeats: false) { [weak self] _ in
            // A run-loop timer fires on the main thread, which is the stage's actor.
            MainActor.assumeIsolated {
                self?.wakeTimer = nil
                self?.refresh()
            }
        }
    }

    private func setFidget(_ next: TrackerAvatarFidgetArt?) {
        if next != fidget {
            fidget = next
        }
    }

    private static func noFidgets() -> TrackerAvatarFidgets<SystemRandomNumberGenerator> {
        TrackerAvatarFidgets(available: [], reducesMotion: true, random: SystemRandomNumberGenerator())
    }
}

/// The selected session's class figure (a worker's: its master's class's familiar), centred on its body in the slot with its soles on the
/// slot's bottom edge. It takes no clicks, and its effects and fidgets draw past the slot unclipped. It runs only while the Battle Report
/// shows.
struct DashboardFigure: View {
    let portrait: SessionPortrait?
    let slot: DashboardFigureSlot
    @Environment(\.pageVisibility) private var page
    @Environment(\.displayScale) private var displayScale
    @State private var stage = DashboardFigureStage()

    var body: some View {
        let key = TrackerAvatarLibrary.catalog.art(for: portrait)
        TrackerAvatar(
            pose: stage.sprites == nil ? nil : .idle,
            sprites: stage.sprites,
            fidget: stage.fidget,
            scale: DashboardFigureLibrary.pixelPoints(for: stage.sprites?.kind ?? .master, displayScale: displayScale),
            isPaused: !page.isShowing
        )
        .frame(width: slot.width, height: slot.height)
        .onChange(of: key, initial: true) { _, key in stage.select(key) }
        .onChange(of: page.isShowing, initial: true) { _, shows in stage.setActive(shows) }
    }
}

/// The detail pane's foot: the message field with the selected session's figure standing to its left. The field is as tall as the slot,
/// which the tallest idle figure sets, and the figure's soles stand on the field's bottom edge.
struct DashboardComposeRow: View {
    let portrait: SessionPortrait?
    let sessionID: String
    let chatShowsOutcome: Bool
    let binding: DashboardComposeBinding
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let slot = DashboardFigureLibrary.slot(displayScale: displayScale)
        HStack(alignment: .bottom, spacing: DashboardFigureLayout.gap) {
            if slot.width > 0 {
                // The field's own bottom inset sits under it, so the figure stands that far up from the row's bottom.
                DashboardFigure(portrait: portrait, slot: slot)
                    .padding(.bottom, DashboardLayout.composeBottomInset)
            }
            DashboardComposeView(
                sessionID: sessionID, chatShowsOutcome: chatShowsOutcome, binding: binding,
                fieldHeight: slot.height > 0 ? slot.height : DashboardLayout.composeHeight
            )
        }
    }
}
