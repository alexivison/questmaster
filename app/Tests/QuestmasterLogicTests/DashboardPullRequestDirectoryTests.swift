import Foundation
import QuestmasterCore
import Testing

/// Where a pull request's diff opens from the Battle Report (`DashboardStore.pullRequestDirectory`).
/// On the main actor: a `DashboardStore` rebuilds on the main queue, and a test holds that queue until it is done.
@MainActor
struct DashboardPullRequestDirectoryTests {
    private static let ownKey = "github.com/owner/repo#1"
    private static let workersKey = "github.com/owner/repo#2"

    private static func pr(_ number: Int, session: String) throws -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": [["session_id": session, "added_at": "2026-12-01T10:00:00Z"]],
        ]
        return try JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A master with a working worker. The master watches the first pull request and the worker the second.
    private static func store(masterPath: String, workerPath: String) throws -> DashboardStore {
        let store = DashboardStore()
        var master = TrackerSession(id: "m", title: "m", repoName: "A", worktreePath: masterPath, agent: "claude", role: "master")
        master.pullRequestsRev = "r1"
        let worker = TrackerSession(id: "w1", title: "w1", repoName: "A", worktreePath: workerPath, agent: "codex", role: "worker", state: "working", parentID: "m")
        let requests = store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: [master, worker])], isVisible: true)
        let request = try #require(requests.pullRequests.first)
        _ = try store.apply([pr(1, session: "m"), pr(2, session: "w1")], for: request)
        store.flushPendingRebuild()
        return store
    }

    @Test static func theOwnersWorktreeWins() throws {
        let store = try store(masterPath: "/work/master", workerPath: "/work/worker")
        expect(store.navigator.shownID == "m", "the pane shows the master")
        expect(store.pullRequestDirectory(forKey: workersKey) == "/work/worker", "the worker watches it, so its worktree, not the shown master's")
        expect(store.pullRequestDirectory(forKey: ownKey) == "/work/master", "the master's own")
        store.navigator.select("w1")
        expect(store.pullRequestDirectory(forKey: ownKey) == "/work/master", "whichever session the pane shows")
    }

    @Test static func aWorkerTheStatusFilterHidesStillOwnsItsPullRequest() throws {
        let store = try store(masterPath: "/work/master", workerPath: "/work/worker")
        store.toggleStatusFilter(.idle)
        expect(store.page.groups.first?.hiddenWorkers.map(\.id) == ["w1"], "the worker is hidden")
        expect(store.pullRequestDirectory(forKey: workersKey) == "/work/worker", "its pull request is still listed, and starts in its worktree")
    }

    @Test static func anOwnerWithoutAWorktreeFallsBackToTheShownSession() throws {
        let store = try store(masterPath: "/work/master", workerPath: "  ")
        expect(store.pullRequestDirectory(forKey: workersKey) == "/work/master", "the shown session's")
    }

    @Test static func anUnknownPullRequestStartsInTheShownSessionsWorktree() throws {
        let store = try store(masterPath: " /work/master\n", workerPath: "/work/worker")
        expect(store.pullRequestDirectory(forKey: "github.com/owner/repo#9") == "/work/master", "trimmed")
    }

    @Test static func noWorktreeAnywhereNamesNoDirectory() throws {
        let store = try store(masterPath: "", workerPath: "")
        expect(store.pullRequestDirectory(forKey: workersKey) == nil && store.pullRequestDirectory(forKey: ownKey) == nil, "tmux picks")
    }
}
