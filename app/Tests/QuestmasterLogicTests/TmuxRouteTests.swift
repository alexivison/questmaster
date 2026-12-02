import Foundation
import QuestmasterCore

struct TmuxRouteTests {
    static func run() throws {
        let fixture = try fixtureData()
        let routes = try TmuxRoute.decodeResponse(fixture)
        try expect(routes.count == 1, "fixture should contain one route")
        let legacy = routes[0]
        try expect(legacy.sessionID == "qm-example" && legacy.label == "default" && legacy.live, "legacy fixture should decode")
        try expect(legacy.arguments(for: ["list-clients"]) == ["-L", "default", "list-clients"], "legacy argv should name its server")

        let named = try TmuxRoute(sessionID: "qm-named", label: "questmaster_dev", configFiles: ["/tmp/user's config.conf", "/tmp/enforced.conf"], live: true, createdUnix: 200)
        try expect(named.arguments(for: ["has-session", "-t", "=qm-named"]) == ["-L", "questmaster_dev", "-f", "/tmp/user's config.conf", "-f", "/tmp/enforced.conf", "has-session", "-t", "=qm-named"], "named argv should preserve separate config paths")
        for label in ["", "../other", "UPPER", "name with space", "name;true", String(repeating: "a", count: 33)] {
            try expect((try? TmuxRoute(sessionID: "qm-x", label: label, configFiles: [], live: true, createdUnix: 1)) == nil, "invalid label should fail: \(label)")
        }
        try expect((try? TmuxRoute(sessionID: "qm-x", label: "questmaster", configFiles: ["relative.conf"], live: true, createdUnix: 1)) == nil, "relative config path should fail")

        try expect(TmuxRoute.surfaceDecision(attachedLabel: "default", targetLabel: "default", clientAttached: true, sessionReappeared: false) == .reuseClient, "same server should reuse an attached client")
        try expect(TmuxRoute.surfaceDecision(attachedLabel: "default", targetLabel: "questmaster", clientAttached: true, sessionReappeared: false) == .newSurface, "cross-server switch needs a new surface")
        try expect(TmuxRoute.surfaceDecision(attachedLabel: "default", targetLabel: "default", clientAttached: true, sessionReappeared: true) == .newSurface, "a reappeared session needs a new surface")
        try expect(TmuxRoute.surfaceDecision(attachedLabel: "default", targetLabel: "default", clientAttached: false, sessionReappeared: false) == .newSurface, "detached client needs a new surface")
        let stopped = try TmuxRoute(sessionID: "qm-stopped", label: "default", configFiles: [], live: false, createdUnix: legacy.createdUnix + 2)
        let newest = try TmuxRoute(sessionID: "qm-new", label: "questmaster", configFiles: ["/tmp/config.conf"], live: true, createdUnix: legacy.createdUnix + 1)
        try expect(TmuxRoute.startupChoice(preferred: legacy.sessionID, routes: [stopped, newest, legacy]) == legacy, "startup should keep a live preference")
        try expect(TmuxRoute.startupChoice(preferred: stopped.sessionID, routes: [stopped, newest, legacy]) == newest, "startup should choose newest live route across servers")
        try startupFallbackPrefersAMaster()
        var cache = TmuxRouteCache()
        try expect(cache.lookup("qm-example") == .fetch, "cache miss should wait for a route fetch")
        cache.remember([legacy])
        try expect(cache.lookup("qm-example") == .cached(legacy), "cache hit should attach immediately")
        switch cache.resolve(for: legacy.sessionID, result: .failure(TmuxRouteError.invalidResponse)) {
        case .success(let route): try expect(route == legacy, "fetch failure should retain a cached route")
        case .failure: throw Failure("cached route should survive a fetch failure")
        }
        switch cache.resolve(for: "qm-missing", result: .failure(TmuxRouteError.invalidResponse)) {
        case .success: throw Failure("uncached fetch failure should fail")
        case .failure: break
        }
        let moved = try TmuxRoute(sessionID: legacy.sessionID, label: "questmaster", configFiles: ["/tmp/config.conf"], live: true, createdUnix: legacy.createdUnix)
        try expect(TmuxRoute.replacement(for: legacy, in: [named, moved]) == moved,
                   "a failed attach may retry only the changed route for its own session")
        try expect(TmuxRoute.replacement(for: legacy, in: [named, legacy]) == nil,
                   "the same route does not justify a retry")
        try expect(TmuxRoute.replacement(for: legacy, in: [named]) == nil,
                   "another session's route cannot be used for an attach")
        switch cache.resolve(for: legacy.sessionID, result: .success([moved])) {
        case .success(let route): try expect(route == moved, "fetch should return the new route")
        case .failure: throw Failure("route change should resolve")
        }
        try expect(cache.lookup(legacy.sessionID) == .cached(moved), "route change should replace the cached route")
        cache.invalidate(legacy.sessionID)
        try expect(cache.lookup(legacy.sessionID) == .fetch, "reappearing session must discard its old route")
        cache.remember([legacy])
        switch cache.resolve(for: legacy.sessionID, result: .failure(TmuxRouteError.invalidResponse), useCachedRouteOnFailure: false) {
        case .success: throw Failure("a reappearing session must not use a cached route after a failed fetch")
        case .failure: break
        }
        if case .unknownMethod(let method) = ServeClientError.responseError("unknown method \"tmux.routes\"") {
            try expect(method == "tmux.routes", "unknown method should keep its name")
        } else {
            throw Failure("known backend error should decode as unknownMethod")
        }
        if case .protocolError = ServeClientError.responseError("unknown method tmux.routes") {
            // A different message does not claim to be the backend's known format.
        } else {
            throw Failure("unrecognized backend error should stay a protocol error")
        }
        print("TmuxRouteTests: all tests passed")
    }

    /// Workers are newer than their master and run headless with a blank pane, so the fallback skips them.
    private static func startupFallbackPrefersAMaster() throws {
        func route(_ id: String, created: Int64, live: Bool = true) throws -> TmuxRoute {
            try TmuxRoute(sessionID: id, label: "questmaster", configFiles: [], live: live, createdUnix: created)
        }
        func row(_ id: String, role: String) -> TrackerSession {
            TrackerSession(id: id, title: id, repoName: "Repo", agent: role == "shell" ? "shell" : "claude", role: role, parentID: role == "worker" ? "qm-master" : "")
        }
        let master = try route("qm-master", created: 100)
        let olderMaster = try route("qm-old-master", created: 50)
        let worker = try route("qm-worker", created: 300)
        let shell = try route("qm-shell", created: 200)
        let deadMaster = try route("qm-dead-master", created: 400, live: false)
        let otherWorker = try route("qm-worker-2", created: 250)
        let unlisted = try route("qm-unlisted", created: 500)
        let rows = [
            row("qm-master", role: "master"), row("qm-old-master", role: "master"), row("qm-dead-master", role: "master"),
            row("qm-worker", role: "worker"), row("qm-shell", role: "shell"),
        ]
        let all = [worker, shell, master, olderMaster, deadMaster]

        try expect(
            TmuxRoute.startupChoice(preferred: "qm-gone", routes: all, sessions: rows) == master,
            "an unavailable last-viewed session falls back to the newest live master, not a newer worker, shell or stopped master"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: nil, routes: all, sessions: rows) == master,
            "no last-viewed session falls back the same way"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: "qm-worker", routes: all, sessions: rows) == worker,
            "a live last-viewed worker is restored as it was: restoring never skips it"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: "qm-gone", routes: [worker, shell], sessions: rows) == shell,
            "with no live master a shell comes before a worker"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: "qm-gone", routes: [worker, otherWorker], sessions: rows + [row("qm-worker-2", role: "worker")])?.sessionID == "qm-worker",
            "with only workers live the newest worker is chosen"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: "qm-gone", routes: [worker, master], sessions: []) == worker,
            "a tracker that has not loaded gives the newest live session"
        )
        try expect(
            TmuxRoute.startupChoice(preferred: "qm-gone", routes: [unlisted, master], sessions: rows)?.sessionID == "qm-master",
            "a session the tracker does not list ranks with the shells, below a master"
        )
        try expect(TmuxRoute.startupChoice(preferred: "qm-gone", routes: [deadMaster], sessions: rows) == nil, "no live session gives none")

        try expect(!TmuxRoute.startupChoiceNeedsSessions(preferred: "qm-worker", routes: all), "a live last-viewed session needs no roles")
        try expect(TmuxRoute.startupChoiceNeedsSessions(preferred: "qm-gone", routes: all), "an unavailable one needs the roles to pick a master")
        try expect(TmuxRoute.startupChoiceNeedsSessions(preferred: nil, routes: all), "so does no last-viewed session")
        try expect(!TmuxRoute.startupChoiceNeedsSessions(preferred: "qm-gone", routes: [master]), "one live session needs no roles")
        try expect(!TmuxRoute.startupChoiceNeedsSessions(preferred: "qm-gone", routes: [deadMaster, master]), "a stopped route does not count")
    }

    private static func fixtureData() throws -> Data {
        var url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        for _ in 0..<8 {
            let path = url.appendingPathComponent("internal/serve/testdata/tmux_routes_response_envelope.json")
            if FileManager.default.fileExists(atPath: path.path) { return try Data(contentsOf: path) }
            url.deleteLastPathComponent()
        }
        throw Failure("tmux routes fixture missing")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
