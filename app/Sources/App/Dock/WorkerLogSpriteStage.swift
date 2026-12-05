import AppKit
import Observation
import QuestmasterCore
import SwiftUI

/// The Worker Log's familiars in the running app: each worker's familiar plays its worker's pose through its own director (the same
/// rules as a worker's familiar in the tracker's avatar slot), and Core's `WorkerLogSpriteMotion` says where each one stands. The views
/// read the lists below and decide none of them.
@MainActor
@Observable
final class WorkerLogSpriteStage {
    /// One worker's familiar: the pose its director plays, and how it is drawn.
    struct Familiar: Identifiable, Equatable {
        let id: String
        /// The class whose familiar this is: the worker's class, which is its master's.
        let classID: String
        let pose: TrackerAvatarPose?
        let beat: Int
        let finish: TimeInterval?
        let enter: TimeInterval?
    }

    /// The familiars of the workers whose class has one, in the tracker's order.
    private(set) var familiars: [Familiar] = []
    /// Every worker of the attached master, familiar or not, in the tracker's order: a lone worker stands beside its tag.
    private(set) var workerIDs: [String] = []
    private(set) var motion = WorkerLogSpriteMotion()
    /// Whether a familiar is on its way from its pill to the tag: the views redraw when it begins and when it ends.
    private(set) var isSliding = false
    /// The attached master's tabs, with their names.
    private(set) var tabs: [WorkerLogWorker] = []
    /// How the pills come and go, and the familiars' entrances.
    private(set) var tabsMotion = WorkerLogTabsMotion()
    /// Whether a pill is joining or leaving, or an entrance is playing (on a pill or beside the tag): the tab row, and the block when it holds a
    /// lone worker's entrance, redraw on every frame while it is.
    private(set) var isAnimatingTabs = false

    /// One pill in the row: a live worker's, or one fading out.
    struct Entry: Identifiable, Equatable {
        let worker: WorkerLogWorker
        let familiar: Familiar?
        let isLeaving: Bool
        var id: String { worker.id }
    }

    @ObservationIgnored private let catalog: TrackerAvatarCatalog
    @ObservationIgnored private var directors: [String: TrackerAvatarDirector] = [:]
    @ObservationIgnored private var workers: [TrackerSession] = []
    @ObservationIgnored private var selectedID: String?
    @ObservationIgnored private let clock: () -> TimeInterval
    @ObservationIgnored private var wakeTimer: Timer?
    /// The workers that left, as they stood: they are drawn until their pill has faded out.
    @ObservationIgnored private var departed: [String: Entry] = [:]

    init(clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        catalog = TrackerAvatarLibrary.catalog
        self.clock = clock
    }

    /// The time the stage reads, which the moving familiar's slide is counted on.
    var now: TimeInterval { clock() }

    /// Feeds the attached master (nil with none), its worker rows and their tabs, and the selected tab (nil for All). Each worker with a
    /// familiar gets a director fed its own row.
    func observe(master: String?, workers: [TrackerSession], tabs names: [WorkerLogWorker], selectedID: String?) {
        let now = clock()
        let gone = Set(tabs.map(\.id)).subtracting(workers.map(\.id))
        for worker in tabs where gone.contains(worker.id) {
            departed[worker.id] = Entry(worker: worker, familiar: familiars.first { $0.id == worker.id }, isLeaving: true)
        }
        tabs = names
        self.workers = workers
        self.selectedID = selectedID
        var kept: [String: TrackerAvatarDirector] = [:]
        for worker in workers where hasFamiliar(worker) {
            var director = directors[worker.id] ?? TrackerAvatarDirector(reducesMotion: Motion.reducesMotion(), catalog: catalog)
            director.observe(worker, at: now)
            kept[worker.id] = director
        }
        directors = kept
        let ids = workers.map(\.id)
        if ids != workerIDs {
            workerIDs = ids
        }
        var next = motion
        next.observe(master: master, selectedID: selectedID, workerIDs: ids, animated: !Motion.reducesMotion(), at: now)
        if next != motion {
            motion = next
        }
        var nextTabs = tabsMotion
        nextTabs.observe(master: master, live: names.map(\.id), entranceSeconds: entranceSeconds(of: workers), at: now, animated: !Motion.reducesMotion())
        if nextTabs != tabsMotion {
            tabsMotion = nextTabs
        }
        let leaving = Set(tabsMotion.departures(at: now).map(\.id))
        departed = departed.filter { leaving.contains($0.key) }
        refresh(at: now)
        TrackerAvatarLibrary.prefetchWorkerLog(
            workers: workers,
            shown: Dictionary(familiars.compactMap { familiar in familiar.pose.map { (familiar.id, $0) } }, uniquingKeysWith: { _, latest in latest }),
            focusedID: WorkerLogSpriteMotion.focusedID(selectedID: selectedID, workerIDs: ids)
        )
    }

    /// The pills in the row at `now`: the live workers' and any still fading out, each with its familiar.
    func entries(at now: TimeInterval) -> [Entry] {
        let live = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tabsMotion.row(at: now).compactMap { id in
            if let worker = live[id] {
                return Entry(worker: worker, familiar: familiars.first { $0.id == id }, isLeaving: false)
            }
            return departed[id]
        }
    }

    /// How long each worker's familiar entrance plays, for the workers whose art has one: at the focus size for a lone worker, whose familiar
    /// stands beside its tag, and at the tab size otherwise.
    private func entranceSeconds(of workers: [TrackerSession]) -> [String: TimeInterval] {
        var seconds: [String: TimeInterval] = [:]
        let size: WorkerLogSpriteSize = workers.count == 1 ? .focus : .tab
        for worker in workers where hasFamiliar(worker) {
            if let key = catalog.art(for: worker), let entrance = TrackerAvatarLibrary.workerLogSprites(for: key.classID, size: size)?.animation.entrance {
                seconds[worker.id] = entrance.seconds
            }
        }
        return seconds
    }

    /// Lets go of every director and the small art, as the log leaves the screen.
    func stop() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        directors = [:]
        // The log shown again is a first sight: nothing slides or joins for what changed while it was away.
        departed = [:]
        tabs = []
        motion = WorkerLogSpriteMotion()
        tabsMotion = WorkerLogTabsMotion()
        isSliding = false
        isAnimatingTabs = false
        TrackerAvatarLibrary.releaseWorkerLog()
    }

    /// Where `id`'s familiar stands at `now`. A view takes one `now` for everything it decides in a pass (`WorkerChatDockView.bottomBlock` reads
    /// `stage.now` once), so the plate's familiar, the moving one and the band's height never disagree at the slide's end.
    func place(of id: String, at now: TimeInterval) -> WorkerLogSpritePlace {
        _ = isSliding
        return motion.place(of: id, workerIDs: workerIDs, at: now)
    }

    /// What `entry`'s pill shows for its familiar at `now`; Core decides.
    func pillFamiliar(of entry: Entry, phase: WorkerLogTabsMotion.Phase?, at now: TimeInterval) -> WorkerLogFamiliarDraw {
        _ = isSliding
        return motion.pillFamiliar(of: entry.id, isLeaving: entry.isLeaving, phase: phase, workerIDs: workerIDs, at: now)
    }

    /// What the place beside the worker tag shows for `id`'s familiar at `now`: it stands there, or plays the entrance of the worker's join.
    func focusFamiliar(of id: String, at now: TimeInterval) -> WorkerLogFamiliarDraw {
        _ = isSliding
        return motion.focusFamiliar(of: id, phase: tabsMotion.phase(of: id, at: now), workerIDs: workerIDs, at: now)
    }

    /// How many small sizes `classID`'s familiar has.
    func sizeCount(of classID: String) -> Int {
        TrackerAvatarLibrary.companions[classID]?.count ?? 0
    }

    private func hasFamiliar(_ worker: TrackerSession) -> Bool {
        guard let key = catalog.art(for: worker), key.kind == .familiar else {
            return false
        }
        return TrackerAvatarLibrary.companions[key.classID] != nil
    }

    private func refresh(at now: TimeInterval) {
        var stepped: [String: TrackerAvatarDirector] = [:]
        var next: [Familiar] = []
        var nextChange: TimeInterval?
        for worker in workers {
            guard var director = directors[worker.id], let key = catalog.art(for: worker) else {
                continue
            }
            let frame = director.frame(at: now)
            stepped[worker.id] = director
            next.append(Familiar(
                id: worker.id,
                classID: key.classID,
                pose: frame.pose,
                beat: frame.beat,
                finish: frame.finishElapsed,
                enter: frame.enterElapsed
            ))
            if let change = frame.nextChange, nextChange == nil || change < nextChange! {
                nextChange = change
            }
        }
        directors = stepped
        if next != familiars {
            familiars = next
        }
        // The familiar that slides rests beside the tag when the slide ends.
        let slide = motion.activeSlide(at: now)
        if (slide != nil) != isSliding {
            isSliding = slide != nil
        }
        if let slide {
            nextChange = min(nextChange ?? .infinity, slide.start + WorkerLogSpriteMotion.Slide.step.seconds)
        }
        // The tab row redraws on every frame while a pill or an entrance is in motion; this wakes it once more for the frame it is over.
        let animatingTabs = tabsMotion.isActive(at: now)
        if animatingTabs != isAnimatingTabs {
            isAnimatingTabs = animatingTabs
        }
        if animatingTabs, let end = tabsMotion.endTime {
            nextChange = min(nextChange ?? .infinity, end)
        }
        scheduleWake(at: nextChange)
    }

    private func scheduleWake(at change: TimeInterval?) {
        wakeTimer?.invalidate()
        wakeTimer = nil
        guard let change else {
            return
        }
        let wait = max(0, change - clock())
        wakeTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            // A run-loop timer fires on the main thread, which is the stage's actor.
            MainActor.assumeIsolated {
                self?.refresh(at: self?.clock() ?? 0)
            }
        }
    }
}

extension TrackerAvatarSprites {
    /// The resting figure's width in points, drawn at `pixel` points an art pixel: its opaque columns, times the pixel size.
    func restWidth(pixel: CGFloat) -> CGFloat {
        guard let columns = restColumns else {
            return 0
        }
        return CGFloat(columns.count) * pixel
    }

    /// The resting figure's height in points: its opaque rows, times the pixel size.
    func restHeight(pixel: CGFloat) -> CGFloat {
        guard let rows = restRows else {
            return 0
        }
        return CGFloat(rows.count) * pixel
    }

    /// How far the middle of the resting figure stands right of the body column the avatar view centres, in points.
    func restCentreOffset(pixel: CGFloat) -> CGFloat {
        guard let columns = restColumns, let body = animation.animation(for: .idle)?.bodyColumn else {
            return 0
        }
        return (CGFloat(columns.lowerBound - body) + CGFloat(columns.count) / 2) * pixel
    }

    /// How far the art drops below its feet row so that the lowest row of the resting figure stands on the baseline: the avatar view puts the feet
    /// row there, and a figure that hovers (or whose tail hangs) stands higher (or lower) than that.
    func restDrop(pixel: CGFloat) -> CGFloat {
        guard let footRow = animation.animation(for: .idle)?.footRow, let lowest = restLowestRow else {
            return 0
        }
        return CGFloat(footRow - lowest) * pixel
    }
}

/// One worker's familiar drawn at a size: the figure's resting box is the view's frame, centred on its pose and standing on its bottom edge, so
/// a parent places the figure itself. The art draws past the box (effects, a bubble, an entrance, a tail), and past the frame of whatever
/// holds it where that lets it (`WorkerLogTabRow`'s strip opens its top), and takes no clicks over its art: with `onSelect` only the resting
/// box does (`WorkerLogSprite.takesClick` says which familiars), and never the art's headroom above it.
struct WorkerLogFamiliarView: View {
    let familiar: WorkerLogSpriteStage.Familiar
    let size: WorkerLogSpriteSize
    let displayScale: CGFloat
    /// How far into its entrance the familiar is, while it plays: the entrance draws in place of the pose.
    var entrance: TimeInterval?
    /// What a click on the resting box does; nil makes the whole familiar take no clicks.
    var onSelect: (() -> Void)?

    var body: some View {
        if let metrics = WorkerLogFamiliarMetrics(classID: familiar.classID, size: size, displayScale: displayScale) {
            TrackerAvatar(
                pose: familiar.pose,
                sprites: metrics.sprites,
                beat: familiar.beat,
                finish: familiar.finish,
                enter: familiar.enter,
                entrance: entrance,
                scale: metrics.pixel
            )
            .frame(width: metrics.width, height: metrics.height)
            .offset(x: -metrics.centreOffset, y: metrics.drop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // The box is the layout frame, which the offset above leaves where the figure rests.
            .overlay {
                if let onSelect {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onSelect)
                }
            }
        }
    }
}

/// A familiar's resting figure at a size: the sprites, the points an art pixel draws at, and the figure's box.
struct WorkerLogFamiliarMetrics {
    let sprites: TrackerAvatarSprites
    let pixel: CGFloat
    let width: CGFloat
    let height: CGFloat
    let centreOffset: CGFloat
    let drop: CGFloat
    /// How high above the band's bottom edge (where the resting figure's lowest row stands) anything of the familiar's can draw: from the lowest
    /// resting row to the highest row its animation names (`TrackerAvatarAnimation.highestDrawnRow`), at this size.
    let reach: CGFloat

    @MainActor
    init?(classID: String, size: WorkerLogSpriteSize, displayScale: CGFloat) {
        guard let sprites = TrackerAvatarLibrary.workerLogSprites(for: classID, size: size) else {
            return nil
        }
        let pixel = CGFloat(WorkerLogSprite.pixelPoints(displayScale: Double(displayScale)))
        self.sprites = sprites
        self.pixel = pixel
        width = sprites.restWidth(pixel: pixel)
        height = sprites.restHeight(pixel: pixel)
        centreOffset = sprites.restCentreOffset(pixel: pixel)
        drop = sprites.restDrop(pixel: pixel)
        let highest = sprites.animation.highestDrawnRow(bubbleHeight: sprites.bubble?.height)
        reach = CGFloat((sprites.restLowestRow ?? 0) + 1 - highest) * pixel
    }
}
