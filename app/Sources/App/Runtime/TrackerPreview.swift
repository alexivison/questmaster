import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
extension RenderPreview {
    /// A list with a master, a shell row, and two masters with their workers' circles.
    @MainActor
    static func breathingListView() -> some View {
        func session(_ id: String, title: String, repo: String, color: String, agent: String = "codex", role: String = "master", state: String = "working", snippet: String, parentID: String = "", workers: Int = 0) -> TrackerSession {
            TrackerSession(id: id, title: title, repoName: repo, displayColor: color, agent: agent, role: role, state: state, snippet: snippet, parentID: parentID, workerCount: workers, elapsedSeedMS: 5_420_000)
        }
        let cursor = session("c", title: "Refine shell aliases for faster navigation", repo: "Dotfiles", color: "lime", snippet: "Implement request routing and recovery")
        let shell = PreviewSamples.shell("s", title: "Local shell", repo: "Dotfiles", color: "lime", state: "active")
        let master = session("m", title: "Design quest progression data model", repo: "Questmaster", color: "yellow", role: "master", snippet: "Update onboarding docs and reference", workers: 2)
        let workerA = session("m1", title: "Add worker grouping to renderer", repo: "Questmaster", color: "yellow", role: "worker", snippet: "Bash: rg -n sampleQuery src/", parentID: "m")
        let workerB = session("m2", title: "Review worker circle badges", repo: "Questmaster", color: "yellow", agent: "claude", role: "worker", state: "blocked", snippet: "Waiting for permission to edit files", parentID: "m")
        let circled = session("k", title: "Trace parser slowdown in large logs", repo: "Scry", color: "magenta", agent: "claude", role: "master", snippet: "Profiled tokenization on long captures", workers: 3)
        let kids = [
            session("k1", title: "One", repo: "Scry", color: "magenta", role: "worker", snippet: "a", parentID: "k"),
            session("k2", title: "Two", repo: "Scry", color: "magenta", role: "worker", snippet: "a", parentID: "k"),
            session("k3", title: "Three", repo: "Scry", color: "magenta", agent: "claude", role: "worker", state: "idle", snippet: "a", parentID: "k"),
        ]
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: [cursor, shell]),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: [master, workerA, workerB]),
            TrackerRepo(id: "scry", name: "Scry", color: "magenta", sessions: [circled] + kids),
        ])
        return PreviewSamples.tracker(store)
    }

    /// The tracker with no sessions and a connected backend: the empty state alone.
    @MainActor
    static func trackerEmptyView() -> some View {
        PreviewSamples.tracker(RuntimeStore(sourceLabel: "preview"))
    }

    /// `TrackerHeader` on the window colour, `Space.section` from the canvas's top left.
    @MainActor
    static func trackerHeaderView() -> some View {
        TrackerHeader()
            .padding(Space.section)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppPalette.window.swiftUI)
    }

    @MainActor
    static func skeletonView() -> some View {
        let store = RuntimeStore(sourceLabel: "preview")
        store.apply(RuntimeUpdate(connection: .connecting))
        return PreviewSamples.tracker(store)
    }

    @MainActor
    static func trackerView(connection: ConnectionState = .connected) -> some View {
        let store = trackerPreviewStore()
        store.apply(RuntimeUpdate(connection: connection))
        return PreviewSamples.tracker(store)
    }

    /// The tracker with the sessions `Property 1=Tracker (Simplified).svg` lays out: seven masters in three projects,
    /// two workers' circles under the second, nine workers under the fourth and three under the sixth. Its strings
    /// are the SVG's. Every session idles unless `states` gives its id one, and `selectedID` is the keyboard cursor.
    @MainActor
    static func trackerListDesignView(states: [String: String] = [:], selectedID: String? = nil) -> some View {
        func session(_ id: String, repo: String, color: String, agent: String, role: String, parent: String = "") -> TrackerSession {
            PreviewSamples.session(
                id, repo, role: role, color: color, agent: agent, parent: parent, state: states[id] ?? "idle",
                snippet: PreviewSamples.listSnippet(role), elapsedSeedMS: nil
            )
        }
        func workers(_ parent: String, repo: String, color: String, _ agents: [String]) -> [TrackerSession] {
            agents.enumerated().map { session("\(parent)-w\($0.offset)", repo: repo, color: color, agent: $0.element, role: "worker", parent: parent) }
        }
        let dotfiles = [
            session("m1", repo: "Dotfiles", color: "lime", agent: "codex", role: "master"),
            session("m2", repo: "Dotfiles", color: "lime", agent: "codex", role: "master"),
        ] + workers("m2", repo: "Dotfiles", color: "lime", ["codex", "codex"])
        let questmaster = [
            session("m3", repo: "Questmaster", color: "yellow", agent: "codex", role: "master"),
            session("m4", repo: "Questmaster", color: "yellow", agent: "codex", role: "master"),
        ] + workers("m4", repo: "Questmaster", color: "yellow", [
            "claude", "codex", "claude", "claude", "codex", "codex", "codex", "codex", "codex",
        ])
        let scry = [
            session("m5", repo: "Scry", color: "blue", agent: "codex", role: "master"),
            session("m6", repo: "Scry", color: "blue", agent: "codex", role: "master"),
            session("m7", repo: "Scry", color: "blue", agent: "codex", role: "master"),
        ] + workers("m6", repo: "Scry", color: "blue", ["codex", "codex", "codex"])
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: questmaster),
            TrackerRepo(id: "scry", name: "Scry", color: "blue", sessions: scry),
        ], current: selectedID ?? "none")
        return PreviewSamples.tracker(store, focus: selectedID == nil ? .terminal : .tracker)
    }

    /// The health pips on the plates: masters at scores 1.0, 0.55 and 0 (the reserve pip alone), 0.9 and one with no score.
    @MainActor
    static func trackerHealthPipsView() -> some View {
        func session(_ id: String, score: Double?) -> TrackerSession {
            TrackerSession(
                id: id, title: "Session Title", repoName: "Example", displayColor: "lime",
                agent: "claude", role: "master", state: "idle",
                snippet: "Ranked exact matches and row...",
                healthScore: score, healthScoreReason: score == nil ? "" : "context 180K of 250K"
            )
        }
        let sessions = [
            session("h1", score: 1.0), session("h2", score: 0.55), session("h3", score: 0), session("h4", score: nil),
            session("h5", score: 0.9),
        ]
        let store = PreviewSamples.trackerStore([TrackerRepo(id: "example", name: "Example", color: "lime", sessions: sessions)])
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// Every gap in a list, all `TrackerListMetrics.spacing`: between plain sessions, after a session's row of worker
    /// circles, between projects, and after a session whose cast row is open. Project one has a plain session, one with
    /// two workers, a plain one casting Bash (its cast row open), a plain one with a row of three, and a plain one; project
    /// two ends on a session with a row of circles; project three has one plain session.
    @MainActor
    static func trackerListGapsView() -> some View {
        let colors = ["Dotfiles": "lime", "Questmaster": "yellow", "Scry": "blue"]
        func session(_ id: String, _ repo: String, role: String = "master", parent: String = "") -> TrackerSession {
            let casting = id == "a3"
            return PreviewSamples.session(
                id, repo, role: role, color: colors[repo] ?? "lime", parent: parent, state: casting ? "working" : "idle",
                snippet: PreviewSamples.listSnippet(role), elapsedSeedMS: nil,
                cast: casting ? TrackerCast(tool: "Bash", startedAt: Date().addingTimeInterval(-2), typicalMS: 6000) : nil
            )
        }
        func workers(_ parent: String, _ repo: String, _ count: Int) -> [TrackerSession] {
            (0..<count).map { session("\(parent)-w\($0)", repo, role: "worker", parent: parent) }
        }
        let dotfiles = [session("a1", "Dotfiles"), session("a2", "Dotfiles")] + workers("a2", "Dotfiles", 2)
            + [session("a3", "Dotfiles"), session("a4", "Dotfiles")] + workers("a4", "Dotfiles", 3) + [session("a5", "Dotfiles")]
        let questmaster = [session("b1", "Questmaster")] + workers("b1", "Questmaster", 2)
        let scry = [session("c1", "Scry")]
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: questmaster),
            TrackerRepo(id: "scry", name: "Scry", color: "blue", sessions: scry),
        ])
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// The list with every status on show: a working master, a selected one that works with two worker circles (one
    /// working), a blocked master, and rows whose circles run through the statuses.
    @MainActor
    static func trackerListStatusView() -> some View {
        trackerListDesignView(
            states: [
                "m1": "working", "m2": "working", "m2-w0": "working",
                "m4-w0": "working", "m4-w2": "blocked", "m4-w3": "needs-input", "m4-w4": "working", "m4-w5": "error",
                "m5": "blocked",
                "m6-w0": "working", "m6-w2": "error",
                "m7": "error",
            ],
            selectedID: "m2"
        )
    }

    /// The shell row in each state: rest, under the pointer, the keyboard cursor (an outline), the attached shell (filled and
    /// bold) and the cursor on the attached shell (both), then the same in a display colour, which tints the title in every
    /// state. `gapless` stacks a short run of them as the tracker does (no gap), an attached row above a cursor row among
    /// them, to show the outlined row stays apart from the filled one; the sheet itself puts `Space.item` between rows.
    @MainActor
    static func shellRowStatesView(gapless: Bool = false) -> some View {
        let states: [(name: String, color: String, viewed: Bool, cursor: Bool, hovered: Bool)]
        if gapless {
            states = [
                ("attached", "", true, false, false), ("cursor", "", false, true, false), ("rest", "", false, false, false),
                ("hovered", "", false, false, true), ("rest again", "", false, false, false),
                ("green attached", "green", true, false, false), ("green cursor", "green", false, true, false),
            ]
        } else {
            states = [
                ("rest", "", false, false, false),
                ("hovered", "", false, false, true),
                ("cursor", "", false, true, false),
                ("attached", "", true, false, false),
                ("attached, cursor", "", true, true, false),
                ("green, rest", "green", false, false, false),
                ("green, hovered", "green", false, false, true),
                ("green, cursor", "green", false, true, false),
                ("green, attached", "green", true, false, false),
                ("green, attached, cursor", "green", true, true, false),
            ]
        }
        return VStack(alignment: .leading, spacing: gapless ? 0 : Space.item) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                let session = TrackerSession(id: "qm-\(state.name)", title: "Shell", repoName: "", displayColor: state.color, agent: "")
                TrackerShellRow(
                    rendered: TrackerRenderedSession(session: session, status: TrackerRenderer.status(for: session), groupColor: AppPalette.muted),
                    isViewed: state.viewed,
                    isSelected: state.cursor,
                    areaFocused: true,
                    shortcutNumber: nil,
                    commandLongPressIsActive: false,
                    previewHovered: state.hovered,
                    onHighlight: {},
                    onActivate: {},
                    onMenu: { _ in }
                )
            }
        }
        .padding(.leading, Space.section)
        .padding(.top, Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// The tracker with masters, workers and the shells under them: one shell attached (filled,
    /// bold), one with a colour, one plain. `extraMasters` lengthens the plates' list until it is cut at the section's
    /// clearance; `extraShells` crowds the section until it stops at its max height and scrolls to `viewedShell`.
    @MainActor
    static func trackerWithShellsView(extraMasters: Int = 0, extraShells: Int = 0, viewedShell: String = "qm-shell-viewed") -> some View {
        let dotfiles = [
            PreviewSamples.session("m1", "dotfiles", sessionClass: "cleric", agent: "claude", state: "working"),
            PreviewSamples.session("m2", "dotfiles", sessionClass: "paladin", agent: "codex"),
            PreviewSamples.session("m2-w0", "dotfiles", role: "worker", sessionClass: "paladin", agent: "codex", parent: "m2", state: "working"),
        ]
        let scry = [PreviewSamples.session("m3", "scry", sessionClass: "rogue", agent: "claude")]
            + (0..<3).map { PreviewSamples.session("m3-w\($0)", "scry", role: "worker", sessionClass: "rogue", agent: $0 == 1 ? "claude" : "codex", parent: "m3", state: "working") }
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "ungrouped", name: "ungrouped", sessions: [PreviewSamples.shell("qm-shell-plain")]),
            TrackerRepo(id: "dotfiles", name: "dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: scry + [PreviewSamples.shell("qm-shell-viewed", color: "green")]),
            TrackerRepo(id: "other", name: "other", sessions: [PreviewSamples.shell("qm-shell-blue", color: "blue")] + (0..<extraShells).map { PreviewSamples.shell("qm-shell-extra-\($0)") }),
            TrackerRepo(id: "more", name: "more", color: "orange", sessions: (0..<extraMasters).map { PreviewSamples.session("more-\($0)", "more", sessionClass: "bard", agent: "claude") }),
        ], current: viewedShell)
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// Two masters in one project: `a` with three workers and `b` with nine, so the last circle shows the "+N" count. `attachedID` is the
    /// attached session; a worker's dot goes on its master's plate.
    @MainActor
    static func trackerCirclesView(attachedID: String?) -> some View {
        let agents = ["codex", "claude", "codex", "claude", "claude", "codex", "claude", "codex", "codex"]
        let sessions = [PreviewSamples.session("a", "scry", sessionClass: "rogue", agent: "claude", state: "working")]
            + (0..<3).map { PreviewSamples.session("a-w\($0)", "scry", role: "worker", sessionClass: "rogue", agent: agents[$0], parent: "a", state: $0 == 0 ? "working" : "idle") }
            + [PreviewSamples.session("b", "scry", sessionClass: "rogue", agent: "codex")]
            + (0..<9).map { PreviewSamples.session("b-w\($0)", "scry", role: "worker", sessionClass: "rogue", agent: agents[$0], parent: "b", state: $0 % 3 == 0 ? "working" : "idle") }
        let store = PreviewSamples.trackerStore([TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: sessions)], current: attachedID)
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// Every class on a master, with each agent's badge, rows of worker circles, a
    /// shell, and a master with no class, which keeps today's agent-logo disc.
    @MainActor
    static func classTrackerView() -> some View {
        let dotfiles = [
            PreviewSamples.session("m1", "dotfiles", sessionClass: "cleric", agent: "claude", state: "working"),
            PreviewSamples.session("m2", "dotfiles", sessionClass: "paladin", agent: "codex"),
            PreviewSamples.session("m2-w0", "dotfiles", role: "worker", sessionClass: "paladin", agent: "codex", parent: "m2", state: "working"),
            PreviewSamples.session("m2-w1", "dotfiles", role: "worker", sessionClass: "paladin", agent: "claude", parent: "m2"),
            PreviewSamples.session("m3", "dotfiles", sessionClass: "rogue", agent: "claude"),
        ] + (0..<3).map { PreviewSamples.session("m3-w\($0)", "dotfiles", role: "worker", sessionClass: "rogue", agent: $0 == 1 ? "claude" : "codex", parent: "m3", state: "working") }
        let questmaster = [
            PreviewSamples.session("m4", "questmaster", sessionClass: "druid", agent: "pi", state: "working"),
            PreviewSamples.session("m5", "questmaster", sessionClass: "barbarian", agent: "pi"),
            PreviewSamples.session("m6", "questmaster", sessionClass: "wizard", agent: "codex", state: "blocked"),
            PreviewSamples.session("m7", "questmaster", sessionClass: "bard", agent: "claude"),
            PreviewSamples.session("m8", "questmaster", sessionClass: "", agent: "codex"),
        ]
        let shell = [PreviewSamples.shell("s1", title: "zsh", repo: "scry", color: "blue")]
        let store = PreviewSamples.trackerStore([
            TrackerRepo(id: "dotfiles", name: "dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "questmaster", color: "orange", sessions: questmaster),
            TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: shell),
        ])
        return PreviewSamples.tracker(store, focus: .terminal)
    }

    /// The same session banner that sits directly beneath the avatar in the tracker column.
    @MainActor
    static func selectedSessionTagView(
        title: String = "Trace Events", id: String = "qm-1789532989", projectName: String = "scry", healthScore: Double? = nil
    ) -> some View {
        SelectedSessionTag(
            content: SelectedSessionTagContent(
                title: title, id: id, projectName: projectName, projectColor: NSColor(hex: 0x7A7AF0), healthScore: healthScore
            ),
            onCopyID: { _ in }
        )
        .frame(width: TrackerAvatarMetrics.slotWidth)
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    static func trackerPreviewStore() -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "root-1")
        let root1 = TrackerSession(
            id: "root-1",
            title: "Refine shell aliases for faster navigation",
            repoName: "Dotfiles",
            displayColor: "lime",
            agent: "codex",
            role: "master",
            state: "working",
            snippet: "Implement request routing and recovery",
            pullRequestCounts: PullRequestCounts(open: 3, draft: 1),
            elapsedSeedMS: 5_420_000
        )
        let root2 = TrackerSession(
            id: "root-2",
            title: "Design quest progression data model",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "master",
            state: "working",
            snippet: "Update onboarding docs and reference",
            workerCount: 3,
            pullRequestCounts: PullRequestCounts(open: 2),
            elapsedSeedMS: 5_420_000
        )
        let worker = TrackerSession(
            id: "worker-1",
            title: "Add worker grouping to renderer",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "worker",
            state: "working",
            snippet: "Bash: rg -n \"sampleQuery\" src/",
            parentID: "root-2",
            elapsedSeedMS: 1_825_000
        )
        let worker2 = TrackerSession(
            id: "worker-2",
            title: "Review worker circle badges",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "pi",
            role: "worker",
            state: "blocked",
            snippet: "Waiting for permission to edit files",
            parentID: "root-2"
        )
        let worker3 = TrackerSession(
            id: "worker-3",
            title: "Check renderer error behavior",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "worker",
            state: "stopped",
            lifecycle: "stopped",
            snippet: "Stopped after validating the changes",
            parentID: "root-2"
        )
        let root3 = TrackerSession(
            id: "root-3",
            title: "Local shell",
            repoName: "Dotfiles",
            displayColor: "lime",
            agent: "shell",
            role: "shell",
            state: "active",
            lifecycle: "active",
            snippet: "cd /tmp"
        )
        let root4 = TrackerSession(
            id: "root-4",
            title: "Trace parser slowdown in large logs",
            repoName: "Scry",
            displayColor: "magenta",
            agent: "claude",
            role: "master",
            state: "needs-input",
            snippet: "Choose whether to keep the new adapter"
        )
        let root5 = TrackerSession(
            id: "root-5",
            title: "Handle malformed capture files",
            repoName: "Scry",
            displayColor: "magenta",
            agent: "claude",
            role: "master",
            state: "error",
            snippet: "Adapter crashed while parsing"
        )
        let repos = [
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: [root1, root3]),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: [root2, worker, worker2, worker3]),
            TrackerRepo(id: "scry", name: "Scry", color: "magenta", sessions: [root4, root5]),
        ]
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: repos)))
        return store
    }
}
#endif
