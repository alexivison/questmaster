#if DEBUG
import QuestmasterCore
import SwiftUI

/// Dev-only: the samples and hosts the render fixtures share.
@MainActor
enum PreviewSamples {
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
}
#endif
