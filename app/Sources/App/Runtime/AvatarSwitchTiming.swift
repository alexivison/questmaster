#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only avatar measurements. Run in a fresh process so the art starts cold.
///
/// - Cache sweep: `RENDER_ONLY=avatar-cache-sweep`, a synthetic pose sweep and a warm off-screen switch.
/// - Switch timing: `RENDER_ONLY=avatar-switch-timing`.
/// - Cold build: each class's, familiar's and company's art built from fresh sprites, with what the first show of each pose costs.
/// - Prefetch: the tracker's prefetch settles first (`AVATAR_SWITCH_NOWAIT=1` skips the wait, to time a switch right after a payload).
/// - Switch: the tracker, hosted headless as the app hosts it, is switched with `setCurrentTerminalSessionID`, the call an attach makes.
///   `notify` runs the observer that feeds the avatar; `shown` runs until a slot view has the attached art and pose.
/// - Repeat: the same payload observed again, what each tracker update and company wake costs on the main thread.
@MainActor
enum AvatarSwitchTiming {
    static func runIfRequested(to dir: String) {
        let modes = ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",") ?? []
        guard modes.contains("avatar-switch-timing") || modes.contains("avatar-cache-sweep") || modes.contains("avatar-company-timing") else {
            return
        }
        var lines: [String] = []
        func log(_ line: String) {
            print(line)
            lines.append(line)
        }
        if modes.contains("avatar-company-timing") {
            companyTimingReport(log)
            try? (lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/avatar-company-timing.txt", atomically: true, encoding: .utf8)
            return
        }
        if modes.contains("avatar-cache-sweep") {
            cacheSweepReport(log)
            try? (lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/avatar-cache-sweep.txt", atomically: true, encoding: .utf8)
            return
        }

        let libraryStart = now()
        _ = TrackerAvatarLibrary.sprites
        _ = TrackerAvatarLibrary.companions
        _ = TrackerAvatarLibrary.catalog
        log(String(format: "library first load (static, all classes): %.2f ms", ms(since: libraryStart)))
        coldBuildReport(log)
        let noWait = ProcessInfo.processInfo.environment["AVATAR_SWITCH_NOWAIT"] == "1"
        trackerSwitchReport(noWait: noWait, log)
        stageRepeatReport(log)
        try? (lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/avatar-switch-timing.txt", atomically: true, encoding: .utf8)
    }

    /// A production 1.5x Fighter working rig, including its figure, front and behind tracks. A separate process measures either
    /// an immediate switch or a settled prefetch, so the shared cache and attempted-demand state start cold in both cases.
    private static func companyTimingReport(_ log: (String) -> Void) {
        guard let sprites = TrackerAvatarLibrary.companions["fighter"]?.first else {
            log("missing Fighter company sprites")
            exit(1)
        }
        let beforeBytes = sprites.cachedByteCount
        if ProcessInfo.processInfo.environment["AVATAR_COMPANY_PREFETCH"] == "1" {
            let start = now()
            sprites.prefetch([.working], priority: .activeCompany)
            guard waitForCacheStability(timeout: 120).settled else {
                log("company prefetch timed out")
                exit(1)
            }
            log(String(format: "fighter 1.5x working prefetch: %.2f ms, prepared %@, retained %.2f MiB",
                       ms(since: start), sprites.hasPreparedPose(.working) ? "yes" : "no",
                       Double(sprites.cachedByteCount - beforeBytes) / 1_048_576))
        }
        let view = TrackerAvatarView(frame: NSRect(x: 0, y: 0, width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight))
        view.sprites = sprites
        let decodes = TrackerAvatarDecodeProbe.count
        let start = now()
        view.configure(pose: .working, beat: 0, finish: nil, reduceMotion: false)
        let coldMs = ms(since: start)
        guard view.probePose == .working else { log("working pose did not show"); exit(1) }
        log(String(format: "fighter 1.5x working switch: %.2f ms, %d synchronous decodes, retained %.2f MiB",
                   coldMs, TrackerAvatarDecodeProbe.count - decodes,
                   Double(sprites.cachedByteCount - beforeBytes) / 1_048_576))
        view.sprites = nil
        view.sprites = sprites
        let warmDecodes = TrackerAvatarDecodeProbe.count
        let warmStart = now()
        view.configure(pose: .working, beat: 0, finish: nil, reduceMotion: false)
        log(String(format: "fighter 1.5x working warm switch: %.2f ms, %d synchronous decodes",
                   ms(since: warmStart), TrackerAvatarDecodeProbe.count - warmDecodes))
    }

    /// A 33-session sweep followed by the oversubscribed all-class idle demand that previously re-decoded on every snapshot.
    private static func cacheSweepReport(_ log: (String) -> Void) {
        _ = TrackerAvatarLibrary.sprites
        _ = TrackerAvatarLibrary.companions
        _ = TrackerAvatarLibrary.catalog
        let beforeBytes = TrackerAvatarLibrary.cachedByteCount
        var sessions = cacheSweepSessions()
        let sessionCount = sessions.count
        log("synthetic avatar cache sweep: 33 sessions (11 masters, 22 workers), all 11 classes; master=studying, workers=pondering+working")
        let prefetchStart = now()
        TrackerAvatarLibrary.prefetch(for: sessions)
        sessions.removeAll(keepingCapacity: false)
        let prefetchWait = waitForCacheStability(timeout: 240)
        guard prefetchWait.settled else {
            log("sweep did not settle before timeout")
            exit(1)
        }
        let afterBytes = TrackerAvatarLibrary.cachedByteCount
        let afterFrames = TrackerAvatarLibrary.cachedFrameCount
        log(String(
            format: "sweep settled=%@ wait %.0f ms; decoded cache %.1f MiB before, %.1f MiB after (%+.1f MiB), %d frames",
            prefetchWait.settled ? "yes" : "no",
            ms(since: prefetchStart),
            Double(beforeBytes) / 1_048_576,
            Double(afterBytes) / 1_048_576,
            Double(afterBytes - beforeBytes) / 1_048_576,
            afterFrames
        ))
        log("released synthetic session rows: \(sessionCount)")

        let oversubscribedSessions = oversubscribedIdleSessions()
        let oversubscribedStart = now()
        let decodedFramesBefore = TrackerAvatarDecodeProbe.prefetchedFrameCount
        let decodedBytesBefore = TrackerAvatarDecodeProbe.prefetchedByteCount
        TrackerAvatarLibrary.prefetch(for: oversubscribedSessions)
        guard waitForCacheStability(timeout: 240).settled else {
            log("oversubscribed idle demand did not settle before timeout")
            exit(1)
        }
        let decodedFrames = TrackerAvatarDecodeProbe.prefetchedFrameCount - decodedFramesBefore
        let decodedBytes = TrackerAvatarDecodeProbe.prefetchedByteCount - decodedBytesBefore
        log(String(
            format: "oversubscribed idle demand: 22 sessions (11 master/worker pairs; all classes), current 1.5x companies; decoded %.1f MiB in %d frames, retained %.1f MiB after %.0f ms",
            Double(decodedBytes) / 1_048_576,
            decodedFrames,
            Double(TrackerAvatarLibrary.cachedByteCount) / 1_048_576,
            ms(since: oversubscribedStart)
        ))
        guard TrackerAvatarLibrary.cachedByteCount <= TrackerAvatarFrameCache.maximumRetainedBytes else {
            log("oversubscribed cache exceeded its byte limit")
            exit(1)
        }

        let repeatedDecodeStart = TrackerAvatarDecodeProbe.prefetchedFrameCount
        for _ in 0..<10 {
            TrackerAvatarLibrary.prefetch(for: oversubscribedSessions)
            guard waitForCacheStability(timeout: 30).settled else {
                log("repeated unchanged demand did not settle before timeout")
                exit(1)
            }
        }
        let repeatedFrames = TrackerAvatarDecodeProbe.prefetchedFrameCount - repeatedDecodeStart
        log("10 unchanged snapshots: additional speculative frame decodes \(repeatedFrames)")
        guard repeatedFrames == 0 else {
            log("unchanged demand repeated speculative decodes")
            exit(1)
        }

        let directRequests = oversubscribedSessions.compactMap { session -> (TrackerSession, TrackerAvatarSprites, TrackerAvatarPose)? in
            guard let artKey = TrackerAvatarLibrary.catalog.art(for: session),
                  let sprites = TrackerAvatarLibrary.sprites[artKey],
                  let pose = TrackerAvatarPose.pose(for: session, catalog: TrackerAvatarLibrary.catalog) else {
                return nil
            }
            return (session, sprites, pose)
        }
        let readyDirectRequests = directRequests.filter { $0.1.hasPreparedPose($0.2) }.count
        log("direct idle avatar/familiar poses retained and prepared: \(readyDirectRequests)/22")
        guard directRequests.count == 22, readyDirectRequests == 22 else {
            log("direct idle art was displaced by speculative company prefetch")
            exit(1)
        }
        let view = TrackerAvatarView(frame: NSRect(
            x: 0, y: 0, width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight
        ))
        let decodeCount = TrackerAvatarDecodeProbe.count
        let switchStart = now()
        for (_, sprites, pose) in directRequests {
            view.sprites = sprites
            view.configure(pose: pose, beat: 0, finish: nil, reduceMotion: false)
            guard view.probePose == pose else {
                log("warm direct switch did not show its requested pose")
                exit(1)
            }
        }
        let synchronousDecodes = TrackerAvatarDecodeProbe.count - decodeCount
        log(String(
            format: "22 warm off-screen direct switches from repeated demand: %.2f ms total; synchronous frame decodes %d",
            ms(since: switchStart), synchronousDecodes
        ))
        if synchronousDecodes != 0 {
            log("warm switch check failed")
            exit(1)
        }
    }

    private static func waitForCacheStability(timeout: TimeInterval) -> (settled: Bool, elapsed: TimeInterval) {
        let started = now()
        while now() - started < timeout {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            if TrackerAvatarSprites.outstandingPrefetchWork == 0 {
                return (true, now() - started)
            }
        }
        return (false, now() - started)
    }

    private static func cacheSweepSessions() -> [TrackerSession] {
        var rows: [TrackerSession] = []
        for sessionClass in SessionClass.allCases {
            let masterID = "qm-cache-\(sessionClass.rawValue)"
            rows.append(cacheSession(masterID, sessionClass: sessionClass.rawValue, state: "working", tool: "Read"))
            rows.append(cacheSession(
                "\(masterID)-pondering", sessionClass: sessionClass.rawValue, parent: masterID, state: "working"
            ))
            rows.append(cacheSession(
                "\(masterID)-working", sessionClass: sessionClass.rawValue, parent: masterID, state: "working", tool: "Edit"
            ))
        }
        return rows
    }

    private static func oversubscribedIdleSessions() -> [TrackerSession] {
        var rows: [TrackerSession] = []
        for classID in SessionClass.allCases.map(\.rawValue) {
            let masterID = "qm-cache-\(classID)"
            rows.append(cacheSession(masterID, sessionClass: classID, state: "idle"))
            rows.append(cacheSession(
                "\(masterID)-worker", sessionClass: classID, parent: masterID, state: "idle"
            ))
        }
        return rows
    }

    private static func cacheSession(
        _ id: String,
        sessionClass: String,
        parent: String = "",
        state: String,
        tool: String? = nil
    ) -> TrackerSession {
        var fields: [String: Any] = [
            "id": id, "title": id, "status": "active", "state": state, "agent": "claude",
            "parent_id": parent, "worker_count": 0, "elapsed_ms": 0, "class": sessionClass, "active_subagents": 0,
        ]
        if let tool {
            fields["cast"] = ["tool": tool, "started_at": "2026-11-27T00:00:00Z", "typical_ms": 0]
        }
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(TrackerSession.self, from: data)
    }

    /// Each class's art, the familiars' and the companies', built from fresh sprites: what the first show of each pose costs in decodes.
    private static func coldBuildReport(_ log: (String) -> Void) {
        guard let resources = AppSymbolStyle.resourceBundle().resourceURL else {
            return
        }
        let shared = resources.appendingPathComponent("Sprites/shared", isDirectory: true)
        log("cold build, fresh sprites per folder (ms): decodeAll = every PNG read and drawn; init = sprites and idle figure;")
        log("  fidgets = availableFidgets; poses = configure each pose once on a new view; frames = PNGs decoded on that path")
        for sessionClass in SessionClass.allCases {
            let classID = sessionClass.rawValue
            let folders: [(String, TrackerAvatarArtKind, URL)] = [
                ("master", .master, resources.appendingPathComponent("Sprites/\(classID)", isDirectory: true)),
                ("familiar", .familiar, resources.appendingPathComponent("Familiars/\(classID)", isDirectory: true)),
                ("company", .familiar, resources.appendingPathComponent("Familiars/\(classID)/company", isDirectory: true)),
            ]
            for (name, kind, folder) in folders where FileManager.default.fileExists(atPath: folder.path) {
                let decodeAll = decodeEveryPNG(in: folder)
                let decodesBefore = TrackerAvatarDecodeProbe.count
                let secondsBefore = TrackerAvatarDecodeProbe.seconds
                let initStart = now()
                guard let sprites = TrackerAvatarSprites(classID: classID, folder: folder, kind: kind, bubbleFolder: shared) else {
                    log("\(classID) \(name): no animation.json")
                    continue
                }
                let initMs = ms(since: initStart)
                let fidgetStart = now()
                _ = sprites.availableFidgets
                let fidgetMs = ms(since: fidgetStart)
                let view = TrackerAvatarView(frame: NSRect(x: 0, y: 0, width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight))
                view.sprites = sprites
                var poseTotal = 0.0
                var poseMax = (ms: 0.0, pose: "")
                for pose in TrackerAvatarPose.allCases where sprites.animation.animation(for: pose) != nil {
                    let poseStart = now()
                    view.configure(pose: pose, beat: 0, finish: nil, reduceMotion: false)
                    let elapsed = ms(since: poseStart)
                    poseTotal += elapsed
                    if elapsed > poseMax.ms {
                        poseMax = (elapsed, String(describing: pose))
                    }
                }
                let frames = TrackerAvatarDecodeProbe.count - decodesBefore
                let frameMs = (TrackerAvatarDecodeProbe.seconds - secondsBefore) * 1000
                log(String(
                    format: "%-10@ %-8@ decodeAll %7.2f  init %6.2f  fidgets %6.2f  poses %7.2f (max %6.2f %@)  frames %3d  decode %7.2f",
                    classID, name, decodeAll, initMs, fidgetMs, poseTotal, poseMax.ms, poseMax.pose, frames, frameMs
                ))
            }
        }
    }

    /// Decodes and draws every PNG in `folder`, the full cost of the art with nothing cached. Returns the milliseconds.
    private static func decodeEveryPNG(in folder: URL) -> Double {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let start = now()
        for file in files where file.pathExtension == "png" {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let context = CGContext(
                      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                continue
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return ms(since: start)
    }

    /// The tracker, hosted headless the way the app hosts it, switched the way the attach does: `setCurrentTerminalSessionID` runs the
    /// tracker's observer (`feedAvatar`), and the timing ends when a slot view shows the attached session's art and pose.
    private static func trackerSwitchReport(noWait: Bool, _ log: (String) -> Void) {
        let sessions = sampleSessions()
        let store = RuntimeStore(sourceLabel: "avatar-switch", currentTerminalSessionID: nil, expandedMasterIDs: ["qm-a", "qm-b", "qm-c"])
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: sessions)])))
        let root = TrackerRootView(store: store, newSessionPresenter: NewSessionSheetPresenter(), destructiveConfirmationPresenter: DestructiveConfirmationPresenter())
        let host = NSHostingView(rootView: root)
        let size = CGSize(width: 320, height: 800)
        host.frame = NSRect(origin: .zero, size: size)
        let window = HeadlessWindow(size: size)
        window.contentView = host
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(noWait ? 0.02 : 0.3))
        if !noWait {
            awaitPrefetch(log)
        }
        let attachedSequence = ["qm-a", "qm-a1", "qm-b", "qm-b1", "qm-a", "qm-c", "qm-a2", "qm-b", "qm-a"]
        log("tracker switch: notify = setCurrentTerminalSessionID (the observer, feedAvatar, both stages); shown = until a slot view has the attached art and pose")
        for (index, attached) in attachedSequence.enumerated() {
            guard let session = sessions.first(where: { $0.id == attached }) else {
                continue
            }
            let catalog = TrackerAvatarLibrary.catalog
            let expectedSprites = catalog.art(for: session).flatMap { TrackerAvatarLibrary.sprites[$0] }
            let expectedPose = TrackerAvatarPose.pose(for: session, catalog: catalog)
            let decodesBefore = TrackerAvatarDecodeProbe.count
            let secondsBefore = TrackerAvatarDecodeProbe.seconds
            let start = now()
            store.setCurrentTerminalSessionID(attached)
            let notifyMs = ms(since: start)
            let shown = settle(host, sprites: expectedSprites, pose: expectedPose, timeout: 3)
            let frames = TrackerAvatarDecodeProbe.count - decodesBefore
            let frameMs = (TrackerAvatarDecodeProbe.seconds - secondsBefore) * 1000
            log(String(
                format: "%2d %-6@ notify %7.2f ms  shown %@  decoded %3d (%6.2f ms)  pose %@",
                index + 1, attached, notifyMs, shown.map { String(format: "%7.2f ms", $0 * 1000) } ?? "timeout",
                frames, frameMs, expectedPose.map { String(describing: $0) } ?? "none"
            ))
        }
        window.close()
    }

    /// Waits for all queued and active prefetch work, including replacements in a full cache, before measuring warm switches.
    private static func awaitPrefetch(_ log: (String) -> Void) {
        let wait = waitForCacheStability(timeout: 240)
        guard wait.settled else { log("prefetch did not settle before timeout"); exit(1) }
        log(String(
            format: "prefetch settled: %d frames, %.1f MB decoded, after %.0f ms",
            TrackerAvatarLibrary.cachedFrameCount, Double(TrackerAvatarLibrary.cachedByteCount) / 1_048_576, wait.elapsed * 1000
        ))
    }

    /// One master's company observed again with nothing changed: the main-thread cost each tracker update and company wake pays.
    private static func stageRepeatReport(_ log: (String) -> Void) {
        let sessions = sampleSessions()
        let avatar = TrackerAvatarStage()
        let company = TrackerCompanyStage()
        avatar.observe(sessions: sessions, attachedID: "qm-a")
        company.observe(sessions: sessions, attachedID: "qm-a")
        var repeats: [String] = []
        for _ in 0..<5 {
            let start = now()
            avatar.observe(sessions: sessions, attachedID: "qm-a")
            let avatarMs = ms(since: start)
            let companyStart = now()
            company.observe(sessions: sessions, attachedID: "qm-a")
            repeats.append(String(format: "%.2f+%.2f", avatarMs, ms(since: companyStart)))
        }
        log("same payload, attached qm-a, observed again (ms, avatar+company): " + repeats.joined(separator: "  "))
    }

    /// Runs the run loop until a slot view shows `sprites` at `pose`, returning the seconds that took; nil on timeout.
    private static func settle(_ host: NSView, sprites: TrackerAvatarSprites?, pose: TrackerAvatarPose?, timeout: TimeInterval) -> TimeInterval? {
        guard let sprites, let pose else {
            return 0
        }
        let start = now()
        while true {
            if avatarViews(in: host).contains(where: { $0.sprites === sprites && $0.probePose == pose }) {
                return now() - start
            }
            if now() - start > timeout {
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.0005))
        }
    }

    private static func avatarViews(in view: NSView) -> [TrackerAvatarView] {
        var found: [TrackerAvatarView] = []
        if let avatarView = view as? TrackerAvatarView {
            found.append(avatarView)
        }
        for subview in view.subviews {
            found += avatarViews(in: subview)
        }
        return found
    }

    /// The master's class, its workers, and two more masters with theirs: the sessions the switches move between.
    private static func sampleSessions() -> [TrackerSession] {
        var rows = [session("qm-a", sessionClass: "bard", state: "idle"), session("qm-b", sessionClass: "cleric", state: "idle"), session("qm-c", sessionClass: "wizard", state: "idle")]
        for index in 1...4 {
            rows.append(session("qm-a\(index)", sessionClass: "bard", parent: "qm-a", state: "working"))
        }
        for index in 1...3 {
            rows.append(session("qm-b\(index)", sessionClass: "cleric", parent: "qm-b", state: "working"))
        }
        for index in 1...2 {
            rows.append(session("qm-c\(index)", sessionClass: "wizard", parent: "qm-c", state: "working"))
        }
        return rows
    }

    private static func session(_ id: String, sessionClass: String, parent: String = "", state: String) -> TrackerSession {
        let fields: [String: Any] = [
            "id": id, "title": id, "status": "active", "state": state, "agent": "claude",
            "parent_id": parent, "worker_count": 0, "elapsed_ms": 0, "class": sessionClass, "active_subagents": 0,
        ]
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(TrackerSession.self, from: data)
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func ms(since start: TimeInterval) -> Double {
        (now() - start) * 1000
    }
}
#endif
