import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
extension RenderPreview {
    /// A plate, a synthetic tall pose and the banner under its sole, to check the overflow's real layer order.
    @MainActor
    static func trackerAvatarFrontView(sprites: TrackerAvatarSprites) -> some View {
        let content = SelectedSessionTagContent(
            title: "Tall Pose Preview", id: "qm-preview", projectName: "preview", projectColor: NSColor(hex: 0x3434A8)
        )
        return VStack(alignment: .leading, spacing: 0) {
            TrackerNameplateBackground(
                artwork: TrackerMasterPlate.artwork, rowHeight: TrackerMasterPlate.canvasSize.height,
                color: AppPalette.inert, showsCursor: false,
                statusColor: nil, ring: .none, text: EmptyView()
            )
            TrackerAvatarSlot(pose: .callingOut, sprites: sprites)
                .zIndex(1)
            SelectedSessionTag(content: content, onCopyID: { _ in })
                .zIndex(2)
        }
        .frame(width: TrackerAvatarFrontPreviewMetrics.canvas.width, height: TrackerAvatarFrontPreviewMetrics.canvas.height, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// A real tracker column: scrolling plates, attached class avatar, its full-width banner, then the pinned shells.
    /// `state` and `tool` set the pose; a class without bundled art keeps the reserved slot and its session banner.
    @MainActor
    static func trackerAvatarView(
        state: String, tool: String? = nil, sessionClass: String = "bard", showsShells: Bool = true,
        keyboardBridge: TrackerKeyboardBridge? = nil, attachedID: String? = "qm-example"
    ) -> some View {
        let attached = TrackerSession(
            id: "qm-example", title: "Trace Events", repoName: "example-app", displayColor: "orange", sessionClass: sessionClass,
            agent: "claude", role: "master", state: state, snippet: "Following event dispatch...", elapsedSeedMS: 186_000,
            cast: tool.map { TrackerCast(tool: $0, startedAt: Date(), typicalMS: 6000) }
        )
        let tools = [
            TrackerSession(id: "m1", title: "Audit aliases", repoName: "sample-tools", displayColor: "lime", sessionClass: "cleric", agent: "claude", role: "master", state: "working", snippet: "Checking aliases across...", elapsedSeedMS: 216_000),
            TrackerSession(id: "m2", title: "Scan packages", repoName: "sample-tools", displayColor: "lime", sessionClass: "paladin", agent: "codex", role: "master", state: "working", snippet: "Resolving package depen...", elapsedSeedMS: 36_000),
        ]
        let shells = showsShells ? (1...3).map { PreviewSamples.shell("s\($0)", repo: "example-app", color: "blue") } : []
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "tools", name: "sample-tools", color: "lime", sessions: tools),
            TrackerRepo(id: "example", name: "example-app", color: "orange", sessions: [attached] + shells),
        ], current: attachedID)
        return PreviewSamples.tracker(store, focus: keyboardBridge == nil ? .terminal : .tracker, keyboardBridge: keyboardBridge)
    }

    /// Uses the tracker's existing keyboard bridge to put its cursor on the last shell while the master stays attached.
    @MainActor
    static func renderTrackerBannerPreview(
        sessionClass: String, showsShells: Bool = true, state: String = "idle", tool: String? = nil,
        summonFrame: Int? = nil, attachedID: String? = "qm-example", to path: String
    ) {
        let bridge = TrackerKeyboardBridge()
        let size = TrackerBannerPreviewMetrics.canvas
        let host = NSHostingView(rootView: trackerAvatarView(
            state: state, tool: tool, sessionClass: sessionClass, showsShells: showsShells, keyboardBridge: bridge, attachedID: attachedID
        ).frame(width: size.width, height: size.height))
        renderView(host, size: size, afterSettle: { host in
            if let summonFrame, let sprites = TrackerAvatarSprites.bundled()[sessionClass],
               let placement = sprites.animation.animation(for: .summoning), let loop = placement.loop,
               let rig = TrackerAvatarFrameRig(pose: .summoning, placement: placement, sprites: sprites) {
                @MainActor func avatar(in view: NSView) -> TrackerAvatarView? {
                    if let avatar = view as? TrackerAvatarView { return avatar }
                    return view.subviews.lazy.compactMap(avatar).first
                }
                if let avatar = avatar(in: host) {
                    // Hold a real authored loop instant, including the character's independently timed track.
                    let effect = loop.behind ?? loop.front
                    let step = effect?.steps.firstIndex { $0.frame == summonFrame } ?? 0
                    let elapsed = (effect?.starts[step] ?? 0) + firstDrawSeconds
                    avatar.configure(pose: nil, beat: 0, finish: nil, reduceMotion: true)
                    rig.place(in: avatar.bounds, scale: 1)
                    for (kind, layer) in [(TrackerAvatarLayer.behind, rig.behind), (.character, rig.character), (.front, rig.front)] {
                        layer.contents = loop.track(for: kind).flatMap { sprites.frame(.summoning, kind, $0.frame(at: elapsed, looping: true)) }
                    }
                    avatar.layer?.addSublayer(rig.root)
                }
            }
            guard showsShells, let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                windowNumber: 0, context: nil, characters: "G", charactersIgnoringModifiers: "G", isARepeat: false, keyCode: 5
            ) else { return }
            _ = bridge.handle(key)
        }, to: path)
    }

    /// The selected class's authored idle and a forced stencil blink, sampled frame by frame into a GIF.
    /// Only runs when RENDER_ONLY names `tracker-avatar-idle-motion`; AVATAR_CLASS selects the class.
    @MainActor
    static func recordTrackerAvatarMotion(to dir: String) {
        let environment = ProcessInfo.processInfo.environment
        guard PreviewSamples.renderOnlyLists("tracker-avatar-idle-motion") else {
            return
        }
        let classID = environment["AVATAR_CLASS"] ?? "bard"
        guard let sprites = TrackerAvatarSprites.bundled()[classID] else {
            print("RenderPreview: no sprites for \(classID)")
            return
        }
        let scale = CGFloat(Int(environment["RENDER_SCALE"] ?? "") ?? 2)
        let priorReduceMotion = Motion.reducesMotion
        Motion.reducesMotion = { false }
        defer { Motion.reducesMotion = priorReduceMotion }
        warmUpFirstWindow()
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        let avatar = TrackerAvatarView(frame: container.bounds)
        avatar.sprites = sprites
        avatar.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: false)
        container.addSubview(avatar)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = container
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let framesPerSecond = 30.0
        let authoredPeriod = sprites.animation.idle?.breathing?.period ?? sprites.animation.animation(for: .idle)?.loop?.seconds ?? 1.6
        let sampleSeconds = max(6, authoredPeriod * Motion.slowdown * 2)
        let began = Date()
        var frames: [CGImage] = []
        var index = 0
        var blinkVisible = false
        while Date().timeIntervalSince(began) < sampleSeconds {
            RunLoop.current.run(until: began.addingTimeInterval(Double(index) / framesPerSecond))
            let elapsed = Date().timeIntervalSince(began)
            let shouldShowBlink = elapsed >= 1 && elapsed < 1 + TrackerAvatarDesign.blinkClosedSeconds
            if shouldShowBlink != blinkVisible {
                avatar.showEyelids(shouldShowBlink)
                blinkVisible = shouldShowBlink
            }
            if let frame = captureLayers(of: container, scale: scale) {
                frames.append(frame)
            }
            index += 1
        }
        RingPreview.writeGIF(frames, to: "\(dir)/tracker-avatar-idle-motion-\(classID).gif")
        window.orderOut(nil)
        print("RenderPreview: recorded \(frames.count) \(classID) avatar frames")
    }

    /// A bard master's session as the tracker payload decodes it, for the avatar's preview timelines.
    private static func avatarPreviewSession(
        id: String,
        state: String = "working",
        parentID: String = "",
        sessionClass: String? = avatarPreviewClass,
        tool: String? = nil,
        exchange: (kind: String, at: String)? = nil,
        subagents: Int = 0
    ) -> TrackerSession {
        var fields: [String: Any] = [
            "id": id, "title": id, "status": "active", "state": state, "agent": "claude",
            "parent_id": parentID, "worker_count": 0, "elapsed_ms": 0,
        ]
        if let sessionClass {
            fields["class"] = sessionClass
        }
        if let tool {
            fields["cast"] = ["tool": tool, "started_at": "2026-10-28T09:00:00Z", "typical_ms": 0]
        }
        if let exchange {
            fields["last_exchange"] = ["kind": exchange.kind, "at": exchange.at]
        }
        fields["active_subagents"] = subagents
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(TrackerSession.self, from: data)
    }

    /// The avatar's own slot, reading the pose from the stage the way the tracker does.
    private struct TrackerAvatarSlotPreview: View {
        let stage: TrackerAvatarStage

        var body: some View {
            TrackerAvatarSlot(pose: stage.pose, sprites: stage.sprites, fidget: stage.fidget, beat: stage.beat, finish: stage.finish, enter: stage.enter)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(AppPalette.window.swiftUI)
        }
    }

    /// The bard's sprites for the avatar previews, read from the app bundle. Without them a preview draws no avatar.
    @MainActor
    private static func previewBardSprites() -> TrackerAvatarSprites? {
        TrackerAvatarSprites.bundled()[avatarPreviewClass]
    }

    /// The class the avatar timelines and the all-poses render draw: the bard, or `AVATAR_CLASS` when it names another.
    private static var avatarPreviewClass: String {
        ProcessInfo.processInfo.environment["AVATAR_CLASS"] ?? "bard"
    }

    /// How long the recorder lets the tracker draw the first pose before its first frame: a run-loop turn is enough.
    private static let firstDrawSeconds: TimeInterval = 0.05

    /// One avatar timeline, recorded at real speed from the stage: each step drives the stage at its offset from the start.
    /// `AVATAR_CLASS` picks the class. Only runs when RENDER_ONLY names it.
    @MainActor
    private static func recordTrackerAvatarTimeline(_ name: String, seconds: Double, steps: [(Double, (TrackerAvatarStage) -> Void)], to dir: String) {
        guard PreviewSamples.renderOnlyLists(name) else {
            return
        }
        let stage = TrackerAvatarStage()
        // The capture is the container's own bounds, so the room under the slot keeps a circle that hangs below its feet.
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight + AvatarPreviewMetrics.overhangRoom)
        let host = NSHostingView(rootView: TrackerAvatarSlotPreview(stage: stage))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = NSRect(x: 0, y: 0, width: TrackerAvatarMetrics.slotWidth, height: size.height)
        host.autoresizingMask = [.height]
        container.addSubview(host)
        recordAnimation(name, root: container, size: size, crop: CGRect(origin: .zero, size: size), duration: seconds, capturesLayers: true, to: dir) {
            // The first pose lands before the first frame, and a turn of the run loop lets the tracker draw it, so frame 0 shows
            // the rig and not an empty slot. The later steps run on their timers.
            for (offset, step) in steps where offset == 0 {
                step(stage)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(firstDrawSeconds))
            for (offset, step) in steps where offset > 0 {
                Timer.scheduledTimer(withTimeInterval: offset, repeats: false) { _ in
                    step(stage)
                }
            }
        }
    }

    @MainActor
    static func recordTrackerAvatarRound2(to dir: String) {
        let master = avatarPreviewSession(id: "qm-m1")
        let channelling = avatarPreviewSession(id: "qm-m1", tool: "Bash")
        let studying = avatarPreviewSession(id: "qm-m1", tool: "Read")
        let done = avatarPreviewSession(id: "qm-m1", state: "done")
        let worker = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil)
        let instructed = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", "2026-10-28T09:00:00Z"))
        let reported = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("report", "2026-10-28T09:00:00Z"))
        func feed(_ sessions: [TrackerSession]) -> (TrackerAvatarStage) -> Void {
            { $0.observe(sessions: sessions, attachedID: "qm-m1") }
        }
        recordTrackerAvatarTimeline("avatar-channelling-effects", seconds: 6, steps: [(0, feed([channelling]))], to: dir)
        recordTrackerAvatarTimeline("avatar-pose-switch", seconds: 2.5, steps: [(0, feed([studying])), (0.5, feed([channelling]))], to: dir)
        // The cast loops for its hold, plays its finish once, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-cast-finish", seconds: 4, steps: [(0, feed([channelling])), (2, feed([master]))], to: dir)
        // A cast that finishes with the studying art: the loop, its two finish frames, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-studying-finish", seconds: 4, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", tool: "Read")])), (2, feed([master]))], to: dir)
        // A cast that holds one finish frame: inscribing shows f4 for the whole finish, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-inscribing-finish", seconds: 4, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", tool: "Edit")])), (2, feed([master]))], to: dir)
        recordTrackerAvatarTimeline("avatar-bow-oneshot", seconds: 4.5, steps: [(0, feed([master])), (0.5, feed([done]))], to: dir)
        // A message plays the release, and a report the catch as it arrives.
        recordTrackerAvatarTimeline("avatar-message-release", seconds: 3, steps: [(0, feed([master, worker])), (0.5, feed([master, instructed]))], to: dir)
        recordTrackerAvatarTimeline("avatar-report-catch", seconds: 3.5, steps: [(0, feed([master, worker])), (0.5, feed([master, reported]))], to: dir)
        let watching = avatarPreviewSession(id: "qm-m1", state: "done", subagents: 1)
        recordTrackerAvatarTimeline("avatar-subagent-scry", seconds: 5, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", subagents: 1)])), (2, feed([watching])), (4, feed([avatarPreviewSession(id: "qm-m1", state: "done")]))], to: dir)
        let casting = avatarPreviewSession(id: "qm-m1", tool: "TodoWrite")
        recordTrackerAvatarTimeline("avatar-spellsong-frames", seconds: 2, steps: [(0, feed([casting]))], to: dir)
        // Two messages in a row, to two workers: the second release queues behind the first and must play its lead-in again.
        let firstMessaged = "2026-10-28T09:00:00Z"
        let secondMessaged = "2026-10-28T09:00:01Z"
        let quietWorker = avatarPreviewSession(id: "qm-w2", parentID: "qm-m1", sessionClass: nil)
        recordTrackerAvatarTimeline("avatar-double-release", seconds: 3.5, steps: [
            (0, feed([master, worker, quietWorker])),
            (0.5, feed([master, avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", firstMessaged)), quietWorker])),
            (0.9, feed([master, avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", firstMessaged)),
                        avatarPreviewSession(id: "qm-w2", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", secondMessaged))])),
        ], to: dir)
    }

    /// Every avatar pose in turn on one view, each held for `allPosesHoldSeconds`: loops cycle, one-shots play once and rest on
    /// their follow-through, and Idle breathes. Only runs when RENDER_ONLY names `avatar-all-poses`.
    @MainActor
    static func recordTrackerAvatarAllPoses(to dir: String) {
        guard PreviewSamples.renderOnlyLists("avatar-all-poses") else {
            return
        }
        let poses: [TrackerAvatarPose] = [
            .pondering, .studying, .inscribing, .channelling, .scrying, .spellsong, .callingOut,
            .release, .summoning, .catching, .bow, .idle,
        ]
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight + AvatarPreviewMetrics.overhangRoom)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        // The slot sits at the top of the container, so the room below it is captured with any overhang.
        let avatar = TrackerAvatarView(frame: NSRect(x: 0, y: size.height - TrackerAvatarMetrics.slotHeight, width: size.width, height: TrackerAvatarMetrics.slotHeight))
        avatar.sprites = previewBardSprites()
        container.addSubview(avatar)
        recordAnimation("avatar-all-poses", root: container, size: size, crop: CGRect(origin: .zero, size: size), duration: Double(poses.count) * allPosesHoldSeconds, capturesLayers: true, to: dir) {
            // The first pose lands before the first frame, as the timelines do, so frame 0 is the pose and not an empty slot.
            avatar.configure(pose: poses[0], beat: 0, finish: nil, reduceMotion: false)
            RunLoop.current.run(until: Date().addingTimeInterval(firstDrawSeconds))
            for (index, pose) in poses.enumerated().dropFirst() {
                Timer.scheduledTimer(withTimeInterval: Double(index) * allPosesHoldSeconds, repeats: false) { _ in
                    avatar.configure(pose: pose, beat: 0, finish: nil, reduceMotion: false)
                }
            }
        }
    }

    /// How long each pose is shown in the all-poses recording: long enough for a cast to play out and rest.
    private static let allPosesHoldSeconds: TimeInterval = 2

    /// Still renders for the avatar's art settings: idle with its eyelids shown over the eyes, and with them open.
    @MainActor
    static func renderTrackerAvatarStills(to dir: String) {
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let avatar = TrackerAvatarView(frame: NSRect(origin: .zero, size: size))
        avatar.sprites = previewBardSprites()
        avatar.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: true)
        avatar.showEyelids(true)
        renderView(avatar, size: size, to: "\(dir)/tracker-avatar-idle-eyelids.png")
        let open = TrackerAvatarView(frame: NSRect(origin: .zero, size: size))
        open.sprites = previewBardSprites()
        open.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: true)
        renderView(open, size: size, to: "\(dir)/tracker-avatar-idle-eyes-open.png")
        renderSummonClearance(to: dir)
    }

    /// The summoning slot with the gap under it and a shell row's top edge in the gap's place: the rune circle hangs below the
    /// feet, so it should stay in the gap, clear of the shell row (drawn as an outline so any overlap shows).
    @MainActor
    private static func renderSummonClearance(to dir: String) {
        let slotSize = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let view = VStack(spacing: 0) {
            TrackerAvatarSlot(pose: .summoning, sprites: previewBardSprites())
                .frame(width: slotSize.width, height: slotSize.height)
            Color.clear
                .frame(height: TrackerListMetrics.verticalPadding)
            Rectangle()
                .stroke(Color.red, lineWidth: AvatarPreviewMetrics.outlineWidth)
                .frame(height: AvatarPreviewMetrics.shellStandIn)
        }
        .frame(width: slotSize.width, height: slotSize.height + TrackerListMetrics.verticalPadding + AvatarPreviewMetrics.shellStandIn, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
        render(view, size: CGSize(width: slotSize.width, height: slotSize.height + TrackerListMetrics.verticalPadding + AvatarPreviewMetrics.shellStandIn), to: "\(dir)/tracker-avatar-summon-clearance.png")
    }

    private enum AvatarPreviewMetrics {
        /// Room under the slot in the recordings: the rune circle hangs about 23 pt below the baseline.
        static let overhangRoom: CGFloat = 30
        static let shellStandIn: CGFloat = 43
        static let outlineWidth: CGFloat = 1
    }

    @MainActor
    enum TrackerAvatarFrontPreviewMetrics {
        static var canvas: CGSize { TrackerAvatarOverflowFixture.canvas }
    }

    private enum TrackerBannerPreviewMetrics {
        static let canvas = CGSize(width: 340, height: 960)
    }
}
#endif
