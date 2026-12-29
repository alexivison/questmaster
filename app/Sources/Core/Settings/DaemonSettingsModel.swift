import Foundation

/// The daemon's reply to `status`, as far as Settings shows it.
public struct DaemonStatus: Decodable, Equatable {
    public var pid: Int
    public var identity: String
    /// When the process started. An app update swaps the build inside the same process, so this can be older than the build.
    public var startedUnix: Int64?
    /// Whether this daemon runs the background jobs, pull request polling among them. One daemon per state root does.
    public var jobs: Bool
    /// The hosts it polls for watched pull requests.
    public var prHosts: [DaemonPRHost]?

    enum CodingKeys: String, CodingKey {
        case pid, identity, jobs
        case startedUnix = "started_unix"
        case prHosts = "pr_hosts"
    }
}

/// How polling one host goes. The daemon keeps this in memory, so it starts empty after a restart or an update.
public struct DaemonPRHost: Decodable, Equatable {
    public var host: String
    public var lastSuccessUnix: Int64?
    /// The latest poll's failure, nil once a poll works.
    public var error: String?
    /// When an error or a rate limit lets the next poll run.
    public var retryUnix: Int64?

    enum CodingKeys: String, CodingKey {
        case host, error
        case lastSuccessUnix = "last_success_unix"
        case retryUnix = "retry_unix"
    }

    public init(host: String, lastSuccessUnix: Int64? = nil, error: String? = nil, retryUnix: Int64? = nil) {
        self.host = host
        self.lastSuccessUnix = lastSuccessUnix
        self.error = error
        self.retryUnix = retryUnix
    }

    public var isFailing: Bool { error != nil }

    /// The row's detail line: when the last good poll was, and when the next one may run if something holds it back.
    public var detail: String {
        var parts = [lastSuccessUnix.map { "last success \(DaemonSettingsModel.time($0))" } ?? "no success since the daemon started or updated"]
        if let retryUnix {
            parts.append("next try \(DaemonSettingsModel.time(retryUnix))")
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// Settings > Daemon: what the daemon last answered, or why it could not be asked.
public struct DaemonSettingsModel: Equatable {
    public let status: DaemonStatus?
    public let failure: String?

    public init(status: DaemonStatus) {
        self.status = status
        failure = nil
    }

    public init(failure: String) {
        status = nil
        self.failure = failure
    }

    public var isRunning: Bool { status != nil }

    /// The app starts a stopped daemon when it asks, so a failed call means it could not be reached, not that it is merely stopped.
    public var statusTitle: String { isRunning ? "Running" : "Not reachable" }

    public var statusDetail: String {
        guard let status else { return failure ?? "" }
        var parts = [status.identity, "pid \(status.pid)"]
        if let started = status.startedUnix {
            parts.append("since \(Self.time(started))")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    public var hosts: [DaemonPRHost] { status?.prHosts ?? [] }

    /// What the polling group says with no host to list; nil when it lists some.
    public var pollingNote: String? {
        guard let status, hosts.isEmpty else { return nil }
        return status.jobs ? "Nothing to poll: no live session watches an open pull request." : "This daemon does not poll pull requests."
    }

    static func time(_ unix: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(unix)).formatted(date: .abbreviated, time: .shortened)
    }
}
