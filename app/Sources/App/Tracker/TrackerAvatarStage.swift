import AppKit
import Observation
import QuestmasterCore

/// The class avatar's state in the running app: Core's event detector, director and fidgets, fed from each tracker payload and the
/// attached session, with one timer for the next change. The attached session's art decides the sprites the avatar draws from: its
/// class's for a master, its master's class's familiar for a worker. The views read `pose`, `fidget`, `finish`, `enter`,
/// `sprites`; they decide none of them.
@MainActor
@Observable
final class TrackerAvatarStage {
    /// The pose on screen, or nil when the attached session shows no avatar.
    private(set) var pose: TrackerAvatarPose?
    /// The idle fidget's art on screen, its figure frame and effect frames, while he fidgets; nil while he breathes.
    private(set) var fidget: TrackerAvatarFidgetArt?
    /// The director's beat count (`TrackerAvatarFrame.beat`): it rises when a pose's cue starts.
    private(set) var beat = 0
    /// How far into the pose's finish the avatar is, while it finishes; nil otherwise.
    private(set) var finish: TimeInterval?
    /// How far into the pose's enter the avatar is, while it enters; nil otherwise.
    private(set) var enter: TimeInterval?
    /// The attached session's sprites, while its art has any: a master's class, or a worker's familiar. The avatar draws from them.
    private(set) var sprites: TrackerAvatarSprites?

    @ObservationIgnored private let artSprites: [TrackerAvatarArtKey: TrackerAvatarSprites]
    @ObservationIgnored private let catalog: TrackerAvatarCatalog
    @ObservationIgnored private var director: TrackerAvatarDirector
    @ObservationIgnored private var fidgets: TrackerAvatarFidgets<SystemRandomNumberGenerator>
    @ObservationIgnored private var detector: TrackerAvatarEventDetector
    @ObservationIgnored private let clock: () -> TimeInterval
    @ObservationIgnored private var wakeTimer: Timer?
    @ObservationIgnored private var artObserver: NSObjectProtocol?
    @ObservationIgnored private var fidgetCount = 0

    /// The clock is the wall clock: a session's working start (`elapsedSince`) is a wall-clock time.
    init(clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        let catalog = TrackerAvatarLibrary.catalog
        artSprites = TrackerAvatarLibrary.sprites
        self.catalog = catalog
        director = TrackerAvatarDirector(reducesMotion: Motion.reducesMotion(), catalog: catalog)
        detector = TrackerAvatarEventDetector(catalog: catalog)
        fidgets = TrackerAvatarFidgets(available: [], reducesMotion: Motion.reducesMotion(), random: SystemRandomNumberGenerator())
        self.clock = clock
    }

    /// Feeds the tracker's sessions and the attached session's id. The attached session's change goes to the director
    /// first, so an attach or switch is a baseline; the events the payload brings follow.
    func observe(sessions: [TrackerSession], attachedID: String?) {
        let now = clock()
        let attached = attachedID.flatMap { id in sessions.first { $0.id == id } }
        let events = detector.observe(sessions, attachedID: attached?.id)
        director.observe(attached, at: now)
        for event in events {
            director.answer(event, at: now)
        }
        useSprites(for: attached)
        refresh(at: now)
    }

    /// Lets go of everything the stage was playing: the timer, the director's queue and the detector's baseline, the sprites and the fidgets.
    /// A stage that shows again is fed as at its first sight, so nothing that happened while it was stopped plays as a cue. For a stage whose
    /// page is hidden (the Battle Report's figure): no timer or director work runs until the next `observe`.
    func stop() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        director = TrackerAvatarDirector(reducesMotion: Motion.reducesMotion(), catalog: catalog)
        detector = TrackerAvatarEventDetector(catalog: catalog)
        fidgets = TrackerAvatarFidgets(available: [], reducesMotion: Motion.reducesMotion(), random: SystemRandomNumberGenerator())
        sprites = nil
        stopObservingArt()
        pose = nil
        fidget = nil
        beat = 0
        finish = nil
        enter = nil
    }

    /// Follows the attached session's art. A change of art starts its fidgets afresh, from its own art.
    private func useSprites(for session: TrackerSession?) {
        let next = catalog.art(for: session).flatMap { artSprites[$0] }
        guard next !== sprites else {
            return
        }
        sprites = next
        startFidgets()
        stopObservingArt()
        guard let next else {
            return
        }
        // A fidget needs the idle pose's frames, which land after the switch: the fidgets start afresh once they have.
        artObserver = NotificationCenter.default.addObserver(forName: .trackerAvatarArtReady, object: next, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let sprites = self.sprites, sprites.availableFidgets.count != self.fidgetCount else {
                    return
                }
                self.startFidgets()
            }
        }
    }

    private func startFidgets() {
        let available = sprites?.availableFidgets ?? []
        fidgetCount = available.count
        fidgets = TrackerAvatarFidgets(available: available, reducesMotion: Motion.reducesMotion(), random: SystemRandomNumberGenerator())
    }

    private func stopObservingArt() {
        if let artObserver {
            NotificationCenter.default.removeObserver(artObserver)
        }
        artObserver = nil
    }

    private func refresh(at now: TimeInterval) {
        let frame = director.frame(at: now)
        let fidgetFrame = fidgets.frame(pose: frame.pose, at: now)
        pose = frame.pose
        fidget = fidgetFrame.art
        beat = frame.beat
        finish = frame.finishElapsed
        enter = frame.enterElapsed
        scheduleWake(at: [frame.nextChange, fidgetFrame.nextChange].compactMap { $0 }.min())
    }

    /// Wakes the director at its next change, if it has one. A change that is due now still wakes once, so a late frame
    /// never waits for the next payload.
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
                self?.wake()
            }
        }
    }

    private func wake() {
        refresh(at: clock())
    }
}

/// The avatar art the app bundles, read once and shared by every stage: the sprites of each class and familiar, by art key, and the
/// catalog that says which art a session draws.
@MainActor
enum TrackerAvatarLibrary {
    static let sprites: [TrackerAvatarArtKey: TrackerAvatarSprites] = {
        var art: [TrackerAvatarArtKey: TrackerAvatarSprites] = [:]
        for (classID, classSprites) in TrackerAvatarSprites.bundled() {
            art[TrackerAvatarArtKey(kind: .master, classID: classID)] = classSprites
        }
        for (classID, familiar) in TrackerAvatarSprites.bundledFamiliars() {
            art[TrackerAvatarArtKey(kind: .familiar, classID: classID)] = familiar
        }
        return art
    }()

    /// Builds the library now. Loading each class's, familiar's and company size's sprites measures its resting figure from one still, so
    /// the app does it at launch, and no switch opens a sprite file for it.
    static func load() {
        _ = sprites
        _ = companions
        _ = catalog
    }

    /// A designed familiar's small sizes, by class id, largest first (`company/1.5x`, `1.25x`, `1x`): what the Worker Log draws in place
    /// of the familiar's full frames, on the 2x device grid.
    static let companions: [String: [TrackerAvatarSprites]] = TrackerAvatarSprites.bundledCompanions()

    /// The small art `classID`'s familiar draws at `size` in the Worker Log: the smallest size on a pill, the largest beside the tag.
    static func workerLogSprites(for classID: String, size: WorkerLogSpriteSize) -> TrackerAvatarSprites? {
        guard let sizes = companions[classID], let index = size.artIndex(sizeCount: sizes.count) else {
            return nil
        }
        return sizes[index]
    }

    static let catalog: TrackerAvatarCatalog = {
        var animations: [String: TrackerAvatarAnimation] = [:]
        var familiars: [String: TrackerAvatarAnimation] = [:]
        for (key, sprites) in sprites {
            switch key.kind {
            case .master: animations[key.classID] = sprites.animation
            case .familiar: familiars[key.classID] = sprites.animation
            }
        }
        return TrackerAvatarCatalog(animations: animations, familiars: familiars)
    }()

    /// The frames the shared LRU currently retains across every class, familiar and company size.
    static var cachedFrameCount: Int {
        TrackerAvatarFrameCache.shared.cachedFrameCount
    }

    /// The decoded size of the retained frames across the library, in bytes.
    static var cachedByteCount: Int {
        TrackerAvatarFrameCache.shared.cachedByteCount
    }

    /// Decodes, ahead of any switch, the art the tracker's sessions show when switched to: each session's pose on its own art. The tracker
    /// calls it on every update, so a session's frames decode before the attach that shows them. Each pose is prefetched once while it
    /// remains demanded; unchanged snapshots do not restart work after eviction; an evicted pose may be retried when demand returns or it
    /// becomes attached.
    static func prefetch(for sessions: [TrackerSession], attachedID: String? = nil, attachedPose: TrackerAvatarPose? = nil) {
        var posesByArt: [TrackerAvatarArtKey: Set<TrackerAvatarPose>] = [:]
        var artOrder: [TrackerAvatarArtKey] = []
        var seenArt: Set<TrackerAvatarArtKey> = []
        var posesBySession: [String: TrackerAvatarPose] = [:]
        for session in sessions {
            guard let key = catalog.art(for: session),
                  let pose = TrackerAvatarPose.pose(
                      for: session, catalog: catalog, turnUsedTool: TrackerAvatarDirector.turnUsedToolWhenSwitched(to: session)
                  ) else {
                continue
            }
            if seenArt.insert(key).inserted {
                artOrder.append(key)
            }
            posesByArt[key, default: []].insert(pose)
            posesBySession[session.id] = pose
        }

        let attached = attachedID.flatMap { id in sessions.first { $0.id == id } }
        let preferredPose = attachedPose ?? attachedID.flatMap { posesBySession[$0] }
        let attachedArt = preferredPose == nil ? nil : catalog.art(for: attached)
        if let attachedArt, let pose = preferredPose {
            let poses = (posesByArt[attachedArt] ?? []).union([pose])
            sprites[attachedArt]?.prefetch(orderedPoses(poses, first: [pose]), priority: .directlySelectable,
                                           overrides: [pose: .attachedAvatar])
        }
        for key in artOrder where key != attachedArt {
            sprites[key]?.prefetch(orderedPoses(posesByArt[key] ?? []), priority: .directlySelectable)
        }
        for key in sprites.keys where !seenArt.contains(key) {
            sprites[key]?.prefetch([])
        }
    }

    /// Decodes, ahead of the draw, the small art the Worker Log shows. `shown` are the poses on screen, by worker: each worker's familiar at its
    /// place's size, at the top of the queue. Every worker's own shown pose also decodes at the other sizes (the slide steps through them), so a
    /// tab selected next opens on warm frames. The `focused` worker's pose decodes at the focus size first.
    static func prefetchWorkerLog(workers: [TrackerSession], shown: [String: TrackerAvatarPose], focusedID: String?) {
        var current: [String: [Int: Set<TrackerAvatarPose>]] = [:]
        var neighbouring: [String: [Int: Set<TrackerAvatarPose>]] = [:]
        var visible: [String: [Int: Set<TrackerAvatarPose>]] = [:]
        for worker in workers {
            guard let key = catalog.art(for: worker), key.kind == .familiar, let sizes = companions[key.classID],
                  let pose = shown[worker.id] ?? TrackerAvatarPose.pose(
                      for: worker, catalog: catalog, turnUsedTool: TrackerAvatarDirector.turnUsedToolWhenSwitched(to: worker)
                  ),
                  let tab = WorkerLogSpriteSize.tab.artIndex(sizeCount: sizes.count),
                  let focus = WorkerLogSpriteSize.focus.artIndex(sizeCount: sizes.count) else {
                continue
            }
            let place = worker.id == focusedID ? focus : tab
            current[key.classID, default: [:]][place, default: []].insert(pose)
            visible[key.classID, default: [:]][place, default: []].insert(pose)
            for other in sizes.indices where other != place {
                neighbouring[key.classID, default: [:]][other, default: []].insert(pose)
            }
        }
        for classID in companions.keys.sorted() {
            guard let sizes = companions[classID] else { continue }
            for (index, art) in sizes.enumerated() {
                let now = current[classID]?[index] ?? []
                let next = neighbouring[classID]?[index] ?? []
                if now.isEmpty && next.isEmpty {
                    art.prefetch([])
                } else {
                    requestCompany(art, current: now, neighboring: next, visible: visible[classID]?[index] ?? [])
                }
            }
        }
    }

    /// Lets the cache reclaim the small art when the Worker Log has nothing on screen.
    static func releaseWorkerLog() {
        for sizes in companions.values {
            sizes.forEach { $0.prefetch([]) }
        }
    }

    private static func orderedPoses(_ poses: Set<TrackerAvatarPose>, first: Set<TrackerAvatarPose> = []) -> [TrackerAvatarPose] {
        let order = TrackerAvatarPose.allCases.filter { poses.contains($0) }
        return order.filter { first.contains($0) } + order.filter { !first.contains($0) }
    }

    private static func requestCompany(
        _ sprites: TrackerAvatarSprites, current: Set<TrackerAvatarPose>, neighboring: Set<TrackerAvatarPose>,
        visible: Set<TrackerAvatarPose> = []
    ) {
        var overrides = Dictionary(uniqueKeysWithValues: current.map { ($0, TrackerAvatarCachePriority.activeCompany) })
        for pose in visible { overrides[pose] = .attachedCompany }
        sprites.prefetch(orderedPoses(current.union(neighboring), first: visible), priority: .speculativeCompany, overrides: overrides)
    }
}
