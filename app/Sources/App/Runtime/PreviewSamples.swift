#if DEBUG
import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: the samples and hosts the render fixtures share.
@MainActor
enum PreviewSamples {
    // MARK: RENDER_ONLY

    /// The names RENDER_ONLY lists, comma-separated; nil when it is unset.
    static var renderOnly: [Substring]? {
        ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",")
    }

    /// Whether RENDER_ONLY lists `name` itself.
    static func renderOnlyLists(_ name: String) -> Bool {
        renderOnly?.contains(Substring(name)) == true
    }

    /// Whether RENDER_ONLY mentions `part` anywhere: a set of fixtures is asked for by any stem that holds it.
    static func renderOnlyMentions(_ part: String) -> Bool {
        ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains(part) == true
    }

    // MARK: Paths

    /// The Code folder under this machine's home directory. A fixture's paths sit under it, so they show as `~` and
    /// no fixture spells out a home directory.
    nonisolated static let codeFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Code")

    // MARK: Tracker

    /// A store holding `repos`, with `current` the session open in the terminal.
    static func trackerStore(_ repos: [TrackerRepo], current: String? = "none") -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: current)
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: repos)))
        return store
    }

    /// The production tracker over `store` on the window colour. `focus` is the region with the keys; the default is
    /// `TrackerRootView`'s own.
    static func tracker(_ store: RuntimeStore, focus: FocusRegion = .tracker, keyboardBridge: TrackerKeyboardBridge? = nil) -> some View {
        TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: focus)),
            keyboardBridge: keyboardBridge,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    // MARK: Sessions

    /// A tracker row titled by its role. The defaults are the plate fixtures': idle, 80 000 ms in, their narration strip.
    static func session(
        _ id: String, _ repo: String, role: String = "master", title: String? = nil, color: String = "indigo", sessionClass: String = "",
        agent: String = "codex", parent: String = "", state: String = "idle", snippet: String = "Ranked exact matches and row...",
        elapsedSeedMS: Int? = 80_000, cast: TrackerCast? = nil, narration: String = ""
    ) -> TrackerSession {
        TrackerSession(
            id: id, title: title ?? (role == "worker" ? "worker-title" : "Session Title"), repoName: repo, displayColor: color,
            sessionClass: sessionClass, agent: agent, role: role, state: state, snippet: snippet, parentID: parent,
            elapsedSeedMS: elapsedSeedMS, narration: narration, cast: cast
        )
    }

    /// The snippet the tracker list design gives a row, shorter on a worker.
    static func listSnippet(_ role: String) -> String {
        role == "worker" ? "Ranked exact matches a..." : "Ranked exact matches and row..."
    }

    /// A plain shell row.
    static func shell(_ id: String, title: String = "Shell", repo: String = "", color: String = "", state: String = "idle") -> TrackerSession {
        TrackerSession(id: id, title: title, repoName: repo, displayColor: color, agent: "shell", role: "shell", state: state, snippet: "")
    }

    /// The master the Worker Log and Watcher fixtures hang their workers under.
    static let logMaster = TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")

    /// A worker of `logMaster`.
    static func logWorker(_ id: String, _ title: String, agent: String) -> TrackerSession {
        TrackerSession(id: id, title: title, repoName: "Repo", agent: agent, role: "worker", parentID: "m")
    }

    // MARK: Pull requests

    /// A pull request decoded from its wire object. With no `status` it is watched and not polled yet.
    static func pullRequest(
        _ number: Int, host: String = "example.com", key: String? = nil, owner: String = "owner", repo: String = "repo",
        watchers: [[String: String]] = [], status: [String: Any]?
    ) -> PullRequestRow {
        var object: [String: Any] = [
            "key": key ?? "\(host)/owner/repo#\(number)", "host": host, "owner": owner, "repo": repo, "number": number, "watchers": watchers,
        ]
        if let status { object["status"] = status }
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// `row` as the Battle Report and the Watcher list it.
    static func displayRow(
        _ row: PullRequestRow, selectedSessionID: String? = nil, sessions: [TrackerSession] = []
    ) -> PullRequestDisplayRow {
        PullRequestDisplayRow.make(from: [row], selectedSessionID: selectedSessionID, sessions: sessions)[0]
    }

    /// An example.com pull request on the Battle Report, with no watcher.
    static func examplePullRequest(
        _ number: Int, title: String, additions: Int, deletions: Int, review: String, ci: String, author: String? = nil,
        state: String = "open", draft: Bool = false, conflicts: Bool = false
    ) -> PullRequestDisplayRow {
        var status: [String: Any] = [
            "state": state, "draft": draft, "conflicts": conflicts, "additions": additions, "deletions": deletions, "stale": false,
            "title": title, "updated_at": "2026-12-01T00:00:00Z",
            "review": review, "ci": ci, "url": "https://example.com/owner/repo/pull/\(number)",
        ]
        if let author { status["author"] = author }
        return displayRow(pullRequest(number, status: status))
    }

    // MARK: Worker Log

    /// A Worker Log store attached to `logMaster` with `workers` under it, holding `entries`; nil leaves its first read on
    /// the way.
    static func attachedLogStore(_ workers: [TrackerSession], entries: [WorkerFeedEntry]?) -> WorkerChatStore {
        let store = WorkerChatStore()
        if let request = store.sync(selectedSessionID: "m", sessions: [logMaster] + workers, isVisible: true), let entries {
            _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        }
        return store
    }

    /// `body` in a dock under the Worker Log's top bar.
    static func workerLogDock(body: some View, isFullTranscript: @escaping () -> Bool = { false }) -> DockShellView {
        let model = DockChromeModel(
            topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true),
            isFullTranscript: isFullTranscript
        )
        return DockShellView(body: NSHostingView(rootView: body), model: model)
    }

    /// The Worker Log dock over `store`, with the keys.
    static func workerLogDock(_ store: WorkerChatStore, stage: WorkerLogSpriteStage? = nil) -> DockShellView {
        workerLogDock(
            body: WorkerChatDockView(store: store, areaFocused: true, stage: stage),
            isFullTranscript: { [store] in store.isFullTranscript }
        )
    }
}
#endif
