import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
extension RenderPreview {
    /// A compacting master's portrait over two pulses, a frame every 1/20 s, from Core Animation's presentation layers
    /// (`<dir>/compacting-pulse-frames/NNN.png`). Only runs when RENDER_ONLY names `compacting-pulse`.
    @MainActor
    static func recordCompactingPulse(to dir: String) {
        let size = CGSize(width: 340, height: 380)
        let host = NSHostingView(rootView: nameplateFixtureView(role: "circles-compacting").frame(width: size.width, height: size.height))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        container.addSubview(host)
        recordAnimation("compacting-pulse", root: container, size: size, crop: CGRect(x: 10, y: 60, width: 160, height: 100), duration: 2 * TrackerCompactingOverlay.pulsePeriod, fps: 20, capturesLayers: true, to: dir) {}
    }

    /// The status a nameplate fixture shows: the status flag in its name, or working.
    private static func fixtureState(_ flags: Set<String>) -> String {
        let states = [("error", "error"), ("idle", "idle"), ("blocked", "blocked"), ("done", "done"), ("needs", "needs-input")]
        return states.first(where: { flags.contains($0.0) })?.1 ?? "working"
    }

    /// One row of the Figma "Tracker Item" variants with the same strings, for side-by-side comparison.
    @MainActor
    static func nameplateFixtureView(role fixture: String) -> some View {
        let fixtureParts = fixture.split(separator: "-").map(String.init)
        let role = fixtureParts[0]
        // Suffixes: a display color, and the row states "selected" (keyboard cursor, no throwaway
        // cursor row above), "attached" (open in the terminal) and "unfocused" (focus is elsewhere).
        let flags = Set(fixtureParts.dropFirst())
        // The "design" flag swaps in the strings and the indigo the plate SVGs show, for side-by-side comparison with them.
        let isDesign = flags.contains("design")
        let displayColor = ["yellow", "magenta"].first(where: flags.contains) ?? (isDesign ? "indigo" : "lime")
        let highlightsFixtureRow = flags.contains("selected") || flags.contains("attached")
        let title = isDesign ? "Session Title" : "Skills Improvements and stuff that ge..."
        let repoName = isDesign ? "Project" : "Title"
        let defaultElapsed = isDesign ? 80_000 : 5_420_000
        // The "compacting" flag puts the master and every second circle (the first, the third) in a compaction.
        let compactingIDs: Set<String> = flags.contains("compacting") ? ["a", "w0", "w2"] : []
        func session(_ id: String, role: String, agent: String = "codex", state: String = fixtureState(flags), lifecycle: String = "active", snippet: String, parentID: String = "", elapsed: Int? = nil) -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : title, repoName: repoName, displayColor: displayColor, agent: agent, role: role, state: state,
                lifecycle: lifecycle, snippet: snippet, parentID: parentID, elapsedSeedMS: elapsed ?? defaultElapsed,
                compacting: compactingIDs.contains(id) ? TrackerCompacting(since: Date().addingTimeInterval(-20), trigger: "auto") : nil
            )
        }
        let snippet = isDesign ? "Ranked exact matches and row..." : "Bash: sed -n ‘241, 460p’ /Users/johndoe/..."
        var sessions: [TrackerSession]
        switch role {
        case "shell":
            sessions = [session("a", role: "shell", agent: "shell", snippet: snippet)]
        case "master":
            sessions = [session("a", role: "master", snippet: snippet)]
        case "stopped":
            sessions = [session("a", role: "master", state: "stopped", lifecycle: "stopped", snippet: snippet)]
        default:
            sessions = [session("a", role: "master", snippet: snippet)]
            let twoGroups = [("codex", "working"), ("codex", "working"), ("claude", "idle"), ("claude", "idle")]
            let sixGroups = twoGroups + [("codex", "idle"), ("codex", "idle"), ("claude", "working"), ("pi", "blocked"), ("pi", "blocked"), ("claude", "idle"), ("claude", "needs-input"), ("codex", "error")]
            // The master SVG's own row: seven codex circles and "+2".
            let designRow = Array(repeating: ("codex", "idle"), count: 9)
            let pills = role.hasPrefix("overflow") ? (isDesign ? designRow : sixGroups) : twoGroups
            for (index, pill) in pills.enumerated() {
                sessions.append(session("w\(index)", role: "worker", agent: pill.0, state: pill.1, snippet: snippet, parentID: "a"))
            }
        }
        let highlightedID = sessions.first?.id ?? ""
        // The first row is the keyboard cursor, so park a throwaway row above the fixture.
        let cursorRow = PreviewSamples.shell("cursor", title: "Cursor", repo: "Cursor", color: "blue", state: "active")
        var repos = [TrackerRepo(id: "title", name: repoName, color: displayColor, sessions: sessions)]
        if !highlightsFixtureRow {
            repos.insert(TrackerRepo(id: "cursor", name: "Cursor", color: "blue", sessions: [cursorRow]), at: 0)
        }
        let store = PreviewSamples.trackerStore(repos, current: flags.contains("attached") || flags.contains("selected") ? highlightedID : "none")
        return PreviewSamples.tracker(store, focus: flags.contains("unfocused") ? .terminal : .tracker)
    }

    /// Each elemental's five poses in the worker slot. Named by RENDER_ONLY=elemental-effects.
    @MainActor
    static func elementalEffectsView() -> some View {
        let familiars = TrackerAvatarSprites.bundledFamiliars()
        let rows = ["sorcerer", "wizard"]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(rows, id: \.self) { classID in
                HStack(spacing: 0) {
                    Text(classID).font(Font(AppFonts.monoSmall)).foregroundStyle(AppPalette.text.swiftUI)
                        .frame(width: 90, alignment: .leading)
                    ForEach(TrackerAvatarPose.familiarPoses, id: \.self) { pose in
                        TrackerAvatarSlot(pose: pose, sprites: familiars[classID])
                            .frame(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
                    }
                }
            }
        }
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    /// Each familiar's five poses in the tracker's own slot, one row per class, each on its first frame: idle, thinking, working, calling
    /// out and the bow. Off-screen, so the sole sits where the tracker puts it. Named by RENDER_ONLY=familiar-slots.
    static func familiarSlotsView() -> some View {
        let familiars = TrackerAvatarSprites.bundledFamiliars()
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(familiars.keys.sorted(), id: \.self) { classID in
                HStack(spacing: 0) {
                    Text(classID).font(Font(AppFonts.monoSmall)).frame(width: 90, alignment: .leading)
                    ForEach(TrackerAvatarPose.familiarPoses, id: \.self) { pose in
                        TrackerAvatarSlot(pose: pose, sprites: familiars[classID])
                            .frame(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
                    }
                }
            }
        }
        .background(AppPalette.window.swiftUI)
    }

    /// A master's portrait with the Command-held shortcut number on, on a whole-point origin, to measure the number's
    /// centring on the disc.
    @MainActor
    static func portraitNumbersView() -> some View {
        ZStack(alignment: .topLeading) {
            TrackerAgentMark(agent: "codex", shortcutNumber: 3, diameter: TrackerMasterPlate.portraitDiameter, logoSide: TrackerMasterPlate.logoSide)
                .offset(x: 5, y: 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// Casts as the Figma mocks show them, through the real tracker: "master" is a master casting Bash 2.5s into its
    /// learned 6s with four workers; "list" adds a master with a worker casting Edit and a third master; "shimmer" is a master running an MCP tool with no learned duration. Narration fills the colour bars.
    @MainActor
    static func castFixtureView(_ fixture: String) -> some View {
        let now = Date()
        func session(_ id: String, role: String, title: String, parent: String = "", cast: TrackerCast? = nil, narration: String = "") -> TrackerSession {
            PreviewSamples.session(
                id, "questmaster", role: role, title: title, parent: parent, state: "working", snippet: "Bash: npm test",
                cast: cast, narration: narration
            )
        }
        let bash = TrackerCast(tool: "Bash", startedAt: now.addingTimeInterval(-2.5), typicalMS: 6000)
        let mcp = TrackerCast(tool: "mcp__linear__save_issue", startedAt: now.addingTimeInterval(-1), typicalMS: 0)
        let edit = TrackerCast(tool: "Edit", startedAt: now.addingTimeInterval(-0.3), typicalMS: 1000)
        let master = session(
            "qm-1", role: "master", title: "Review PRs", cast: fixture == "shimmer" ? mcp : bash,
            narration: "It seems that something is still failing in the login flow."
        )
        let workers = (0..<4).map { session("qm-1-w\($0)", role: "worker", title: "worker-title", parent: "qm-1") }
        var sessions = [master] + workers
        if fixture == "list" {
            sessions += [
                session("qm-2", role: "master", title: "Plan release", narration: "Drafting the changelog from the merged PRs."),
                session("qm-2-w", role: "worker", title: "worker-title", parent: "qm-2", cast: edit, narration: "Ranked exact matches and rows by recency."),
                session("qm-3", role: "master", title: "Fix login", narration: "Waiting for review on #312."),
            ]
        }
        let store = PreviewSamples.trackerStore([TrackerRepo(id: "questmaster", name: "questmaster", color: "indigo", sessions: sessions)])
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// A master with eight workers and a master with one, with class portraits carrying the agent's badge at the corner.
    @MainActor
    static func classPlatesView() -> some View {
        let workers = (0..<8).map { PreviewSamples.session("a-w\($0)", "project", role: "worker", sessionClass: "paladin", parent: "a") }
        let casting = PreviewSamples.session(
            "a", "project", sessionClass: "paladin", state: "working",
            cast: TrackerCast(tool: "Bash", startedAt: Date().addingTimeInterval(-2.5), typicalMS: 6000)
        )
        let sessions = [casting] + workers + [
            PreviewSamples.session("b", "project", sessionClass: "wizard"),
            PreviewSamples.session("b-w", "project", role: "worker", sessionClass: "wizard", parent: "b", state: "working"),
        ]
        let store = PreviewSamples.trackerStore([TrackerRepo(id: "project", name: "project", color: "indigo", sessions: sessions)])
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// Every bundled class as a master plate with four worker circles. The master artwork, worker circles and badge
    /// marks are production views.
    @MainActor
    static func trackerAllClassPlatesView() -> some View {
        let classes: [SessionClass] = [.cleric, .rogue, .paladin, .wizard, .barbarian, .druid, .bard]
        let sessions = classes.flatMap { sessionClass -> [TrackerSession] in
            let masterID = "class-\(sessionClass.rawValue)"
            let master = TrackerSession(
                id: masterID,
                title: "\(sessionClass.displayName) session",
                repoName: "Questmaster",
                displayColor: "indigo",
                sessionClass: sessionClass.rawValue,
                agent: "codex",
                role: "master",
                state: "idle",
                snippet: "Checking portrait details"
            )
            let workers = (0..<4).map { index in
                TrackerSession(
                    id: "\(masterID)-w\(index)",
                    title: "Worker \(index)",
                    repoName: "Questmaster",
                    displayColor: "indigo",
                    sessionClass: sessionClass.rawValue,
                    agent: "claude",
                    role: "worker",
                    state: "idle",
                    snippet: "Reviewing the class art",
                    parentID: masterID
                )
            }
            return [master] + workers
        }
        var snapshot = RuntimeSnapshot.empty(sourceLabel: "preview")
        snapshot.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "indigo", sessions: sessions),
        ])))
        let groups = TrackerRenderer.tracker(snapshot).repos.flatMap(\.groups)

        return VStack(alignment: .leading, spacing: Space.group) {
            Text("Tracker plates")
                .font(AppFonts.trackerTitle.swiftUI)
                .foregroundStyle(AppPalette.accent.swiftUI)
            VStack(alignment: .leading, spacing: Space.section) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: Space.row) {
                        Text(SessionClass(id: group.root.session.sessionClass)?.displayName ?? "Class")
                            .font(AppFonts.monoSmall.swiftUI)
                            .foregroundStyle(AppPalette.textMeta.swiftUI)
                        classPlateFixtureRow(group.root, workers: group.workers)
                    }
                }
            }
        }
        .padding(Space.section)
        .frame(width: 580, height: 1240, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// One production master plate with its portrait badge and the real worker-circle row.
    @MainActor
    private static func classPlateFixtureRow(_ rendered: TrackerRenderedSession, workers: [TrackerRenderedSession]) -> some View {
        typealias Plate = TrackerMasterPlate
        let session = rendered.session
        let portrait = SessionPortrait(session: session)
        let hasWorkers = !workers.isEmpty
        return ZStack(alignment: .topLeading) {
            TrackerNameplateBackground(
                artwork: Plate.artwork,
                rowHeight: Plate.canvasSize.height,
                color: rendered.groupColor,
                showsCursor: false,
                statusColor: nil,
                ring: .none,
                portrait: portrait,
                text: EmptyView()
            )
            classPlateFixtureText(rendered)
            if portrait != nil {
                classPlateFixtureBadge(agent: session.agent)
                    .offset(x: Plate.badgeOrigin.x, y: Plate.badgeOrigin.y)
            }
            if hasWorkers {
                TrackerWorkerSummaryRow(workers: workers)
                    .offset(x: Plate.circlesX, y: Plate.circlesY)
            }
        }
        .frame(
            width: Plate.canvasSize.width,
            height: Plate.rowHeight(showsCircles: hasWorkers),
            alignment: .topLeading
        )
    }

    @MainActor
    private static func classPlateFixtureText(_ rendered: TrackerRenderedSession) -> some View {
        let session = rendered.session
        let title = session.title.isEmpty ? session.id : session.title
        let snippet = TrackerRenderer.snippet(for: session)
        typealias Plate = TrackerMasterPlate
        return ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: "Questmaster",
                font: AppFonts.monoSmall,
                color: TrackerNameplateColor.barLightness(rendered.groupColor),
                x: Plate.textX,
                width: Plate.textRightEdge - Plate.textX,
                baseline: Plate.projectBaseline
            )
            TrackerPlateLine(
                text: title,
                font: AppFonts.trackerTitle,
                color: AppPalette.text,
                x: Plate.textLayout.titleX,
                width: Plate.textLayout.titleWidth(time: ""),
                baseline: Plate.textLayout.titleBaseline,
                castsShadow: true
            )
            if !snippet.isEmpty {
                TrackerPlateLine(
                    text: snippet,
                    font: AppFonts.trackerSummary,
                    color: AppPalette.textMeta,
                    x: Plate.textX,
                    width: Plate.textRightEdge - Plate.textX,
                    baseline: Plate.snippetBaseline,
                    castsShadow: true
                )
            }
        }
    }

    @MainActor
    private static func classPlateFixtureBadge(agent: String) -> some View {
        ZStack {
            Circle().fill(AppPalette.panel.swiftUI)
            Circle().strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
            if let image = TrackerAgentMark.image(
                for: agent,
                side: TrackerPlateDesign.badgeLogoSide,
                tint: AppPalette.agentMarkTint
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: TrackerPlateDesign.badgeLogoSide, height: TrackerPlateDesign.badgeLogoSide)
                    .clipShape(Circle())
            }
        }
        .frame(width: TrackerPlateDesign.badgeDiameter, height: TrackerPlateDesign.badgeDiameter)
    }
}
#endif
