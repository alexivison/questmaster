import CryptoKit
import Darwin
import Foundation
import QuestmasterCore

struct TerminalTmuxClient: Equatable {
    let name: String
    let sessionID: String
    let created: Int
    let pid: Int?
}

enum EmbeddedTmuxClientResolver {
    static func embeddedClientName(
        baselineClientNames: Set<String>,
        targetSessionID: String?,
        clients: [TerminalTmuxClient]
    ) -> String? {
        guard let targetSessionID else {
            return nil
        }
        let candidates = clients.filter {
            $0.sessionID == targetSessionID && !baselineClientNames.contains($0.name)
        }
        return candidates.count == 1 ? candidates[0].name : nil
    }
}

enum EmbeddedTmuxClientSwitchOutcome {
    case switched(clientName: String)
    case createSurface(clientDiscovery: Result<[TerminalTmuxClient], Error>)
}

enum EmbeddedTmuxClientSwitcher {
    /// Tries the known embedded client before listing clients. Discovery is only
    /// needed when the tracked client is missing or its switch fails; recovery
    /// only retries a client tied unambiguously to the previous target session.
    static func switchClient(
        trackedClientName: String?,
        baselineClientNames: Set<String>,
        targetSessionID: String?,
        discoverClients: () -> Result<[TerminalTmuxClient], Error>,
        attemptSwitch: (String) -> Bool
    ) -> EmbeddedTmuxClientSwitchOutcome {
        if let trackedClientName, attemptSwitch(trackedClientName) {
            return .switched(clientName: trackedClientName)
        }

        let clientDiscovery = discoverClients()
        guard case .success(let clients) = clientDiscovery else {
            return .createSurface(clientDiscovery: clientDiscovery)
        }

        var candidate: TerminalTmuxClient?
        if let targetSessionID {
            if let trackedClientName, let tracked = clients.first(where: { $0.name == trackedClientName }) {
                if tracked.sessionID == targetSessionID {
                    candidate = tracked
                }
            } else if let discoveredName = EmbeddedTmuxClientResolver.embeddedClientName(
                baselineClientNames: baselineClientNames,
                targetSessionID: targetSessionID,
                clients: clients
            ) {
                candidate = clients.first(where: { $0.name == discoveredName })
            }
        }

        if let candidate, attemptSwitch(candidate.name) {
            return .switched(clientName: candidate.name)
        }
        return .createSurface(clientDiscovery: clientDiscovery)
    }
}

enum TerminalTmuxClientBaseline {
    /// Uses a known snapshot when available. A failed earlier discovery gets one
    /// fresh retry; an initial failure also gets one retry before surfacing it.
    static func names(
        from clientDiscovery: Result<[TerminalTmuxClient], Error>?,
        refresh: () -> Result<[TerminalTmuxClient], Error>
    ) throws -> Set<String> {
        switch clientDiscovery {
        case .success(let clients)?:
            return Set(clients.map(\.name))
        case .failure?:
            return Set(try refresh().get().map(\.name))
        case nil:
            let first = refresh()
            switch first {
            case .success(let clients):
                return Set(clients.map(\.name))
            case .failure:
                return Set(try refresh().get().map(\.name))
            }
        }
    }
}

enum TerminalTmuxClientProcess {
    static let clientListFormat = "#{client_name}\t#{client_session}\t#{client_created}\t#{client_pid}"
    private static var didLogListClientsFailure = false
    private static let logLock = NSLock()

    static func listClients(tmuxPath: String, route: TmuxRoute, environment: [String: String]? = nil) -> [TerminalTmuxClient] {
        switch listClientsSnapshot(tmuxPath: tmuxPath, route: route, environment: environment) {
        case .success(let clients): return clients
        case .failure: return []
        }
    }

    static func listClientsSnapshot(
        tmuxPath: String,
        route: TmuxRoute,
        environment: [String: String]? = nil
    ) -> Result<[TerminalTmuxClient], Error> {
        do {
            return .success(parseClientList(try run(
                executable: tmuxPath,
                arguments: listClientsArguments(route: route),
                environment: environment
            )))
        } catch {
            logListClientsFailure(tmuxPath: tmuxPath, error: error)
            return .failure(error)
        }
    }

    static func listClientsArguments(route: TmuxRoute) -> [String] {
        route.arguments(for: ["list-clients", "-F", clientListFormat])
    }

    static func sessionExists(tmuxPath: String, route: TmuxRoute, environment: [String: String]) throws -> Bool {
        do {
            _ = try run(executable: tmuxPath, arguments: route.arguments(for: ["has-session", "-t", exactSessionTarget(route.sessionID)]), environment: environment)
            return true
        } catch let error as TerminalTmuxCommandError where error.status == 1 {
            return false
        }
    }

    static func parseClientList(_ output: String) -> [TerminalTmuxClient] {
        output
            .split(separator: "\n")
            .compactMap { line in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard parts.count == 4,
                      !parts[0].isEmpty,
                      !parts[1].isEmpty else {
                    return nil
                }
                return TerminalTmuxClient(
                    name: String(parts[0]),
                    sessionID: String(parts[1]),
                    created: Int(parts[2]) ?? 0,
                    pid: Int(parts[3])
                )
            }
    }

    static func syncSessionEnvironment(tmuxPath: String, route: TmuxRoute, environment: [String: String]) throws {
        var processEnvironment = environment
        // The old shell script did `unset TMUX TMUX_PANE` before calling tmux;
        // strip them from the subprocess env for the same reason (never let the
        // spawned tmux attach to a stray socket).
        processEnvironment.removeValue(forKey: "TMUX")
        processEnvironment.removeValue(forKey: "TMUX_PANE")
        // Best-effort like the old per-line `|| true`: a vanished session must
        // not fail the switch.
        _ = try? run(
            executable: tmuxPath,
            arguments: sessionEnvironmentSyncArguments(route: route, environment: environment),
            environment: processEnvironment
        )
    }

    /// One argv for the whole sync: tmux treats a literal ";" argument as a
    /// command separator, so sequential subprocess spawns become one.
    static func sessionEnvironmentSyncArguments(route: TmuxRoute, environment: [String: String]) -> [String] {
        let keys = [
            "HOME",
            "XDG_CONFIG_HOME",
            "XDG_DATA_HOME",
            "XDG_CACHE_HOME",
            "SHELL",
            "PATH",
            "LANG",
            "LC_ALL",
            "LC_CTYPE",
            "USER",
            "LOGNAME",
            "TMPDIR",
            "QUESTMASTER_APP",
            "QUESTMASTER_STATE_ROOT",
            "QUESTMASTER_HOME",
            "QUESTMASTER_BIN",
            "QUESTMASTER_PATH_PREFIX",
        ]
        let target = exactSessionTarget(route.sessionID)
        var args: [String] = []
        func add(_ command: [String]) {
            if !args.isEmpty { args.append(";") }
            args.append(contentsOf: command)
        }
        for key in keys {
            if let value = environment[key], !value.isEmpty {
                add(["set-environment", "-t", target, key, value])
            } else {
                add(["set-environment", "-t", target, "-r", key])
            }
        }
        for key in ["ZDOTDIR", "QUESTMASTER_TMUX_STARTUP_SCRIPT", "TMUX", "TMUX_PANE", "TMUX_TMPDIR"] {
            add(["set-environment", "-t", target, "-r", key])
        }
        return route.arguments(for: args)
    }

    /// tmux matches a bare session name by prefix, so "qm-123" reaches "qm-123-456"
    /// when no session has the exact name. The "=" forces an exact match.
    private static func exactSessionTarget(_ sessionID: String) -> String {
        "=\(sessionID)"
    }

    static func switchClient(
        tmuxPath: String,
        route: TmuxRoute,
        clientName: String,
        environment: [String: String]? = nil
    ) throws {
        _ = try run(
            executable: tmuxPath,
            arguments: switchClientArguments(route: route, clientName: clientName),
            environment: environment
        )
    }

    static func switchClientArguments(route: TmuxRoute, clientName: String) -> [String] {
        route.arguments(for: ["switch-client", "-c", clientName, "-t", exactSessionTarget(route.sessionID)])
    }

    static func openEditorWindow(
        tmuxPath: String,
        route: TmuxRoute,
        path: String,
        shell: String,
        environment: [String: String]
    ) throws {
        var processEnvironment = environment
        for key in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] {
            processEnvironment.removeValue(forKey: key)
        }
        _ = try run(
            executable: tmuxPath,
            arguments: editorWindowArguments(route: route, path: path, shell: shell),
            environment: processEnvironment
        )
    }

    static func editorWindowArguments(route: TmuxRoute, path: String, shell: String) -> [String] {
        // The path is a separate positional argument to the login shell. It is
        // never interpolated into the script that expands the user's EDITOR.
        let script = """
        artifact_path=$1
        if [ -z "$EDITOR" ]; then
          printf 'Set $EDITOR to open Markdown artifacts.\\n'
          exec "$SHELL" -i
        fi
        eval "set -- $EDITOR"
        exec "$@" "$artifact_path"
        """
        let command = [shell, "-lic", script, "_", path].map(editorShellQuote).joined(separator: " ")
        return route.arguments(for: ["new-window", "-t", exactSessionTarget(route.sessionID), "-n", "Artifact", "-c", URL(fileURLWithPath: path).deletingLastPathComponent().path, command])
    }

    /// Opens the reviewer for a pull request as a window of the route's session, or selects the window it already has. `directory` is where a new or
    /// restarted reviewer starts; nil leaves that to tmux.
    static func openReviewWindow(
        tmuxPath: String,
        route: TmuxRoute,
        key: String,
        url: URL,
        command: String,
        environment: [String: String],
        directory: String? = nil
    ) throws {
        let session = "\(exactSessionTarget(route.sessionID)):"
        let option = "@questmaster_review"
        let digest = SHA256.hash(data: Data("\(key)\n\(command)".utf8))
        let reviewID = digest.map { String(format: "%02x", $0) }.joined()
        let paneFormat = "#{pane_id}\t#{window_id}"
        func tmux(_ arguments: [String]) throws -> String {
            try run(executable: tmuxPath, arguments: route.arguments(for: arguments), environment: environment)
        }

        // tmux expands formats in a start directory, `#(…)` running a command, so every `#` of the path is doubled.
        let directoryArguments = directory.map { ["-c", $0.replacingOccurrences(of: "#", with: "##")] } ?? []
        var reviewerArguments: [String] = []
        if let path = environment["PATH"] {
            reviewerArguments += ["-e", "PATH=\(path)"]
        }
        // Older tmux versions scroll a line for their exit banner. Leave a blank line at the top for it.
        let script = """
        printf '\\nOpening PR reviewer…\\n'
        /bin/sh -c "$1" questmaster-review "$2"
        status=$?
        if [ "$status" -ne 0 ]; then
          printf '\\nReviewer exited with status %s. Press d on the pull request to reopen.\\n' "$status"
        fi
        exit "$status"
        """
        // The user supplies the command prefix. The PR URL is a quoted positional argument.
        reviewerArguments += ["/bin/sh", "-c", script, "questmaster-review", "\(command) \"$1\"", url.absoluteString]

        let panes = try tmux(["list-panes", "-s", "-t", session, "-F", "\(paneFormat)\t#{pane_dead}\t#{\(option)}"])
        let existing = panes.split(whereSeparator: \.isNewline).lazy
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
            .first { $0.count == 4 && $0[3] == reviewID }

        if let existing, let pane = ReviewPane(existing) {
            var arguments = [
                "set-option", "-p", "-t", pane.id, "remain-on-exit", "failed", ";",
                "select-window", "-t", "\(session)\(pane.window)", ";",
                "select-pane", "-t", pane.id,
            ]
            if existing[2] == "1" {
                // A quick success can close the pane, so select it before starting the reviewer.
                arguments += [";", "respawn-pane", "-t", pane.id] + directoryArguments + reviewerArguments
            }
            _ = try tmux(arguments)
            return
        }

        let title = key.split(separator: "/").last.map(String.init) ?? key
        // Select the window on creation. The setup process keeps it alive until remain-on-exit is set.
        let arguments = ["new-window", "-P", "-F", paneFormat, "-t", session, "-n", "Review \(title)"] + directoryArguments + ["/bin/sleep", "30"]
        let output = try tmux(arguments).trimmingCharacters(in: .newlines)
        guard let pane = ReviewPane(output.split(separator: "\t")) else {
            throw ReviewPaneError.invalidResponse
        }
        do {
            _ = try tmux([
                "set-option", "-p", "-t", pane.id, "remain-on-exit", "failed", ";",
                "set-option", "-q", "-p", "-t", pane.id, "remain-on-exit-format", "", ";",
                "set-option", "-p", "-t", pane.id, option, reviewID, ";",
                "respawn-pane", "-k", "-t", pane.id,
            ] + directoryArguments + reviewerArguments)
        } catch {
            _ = try? tmux(["kill-pane", "-t", pane.id])
            throw error
        }
    }

    private struct ReviewPane {
        let id: String
        let window: String

        init?(_ fields: [Substring]) {
            guard fields.count >= 2, fields[0].first == "%", Int(fields[0].dropFirst()) != nil,
                  fields[1].first == "@", Int(fields[1].dropFirst()) != nil else { return nil }
            id = String(fields[0])
            window = String(fields[1])
        }
    }

    private enum ReviewPaneError: LocalizedError {
        case invalidResponse

        var errorDescription: String? { "tmux did not return the review pane and window IDs." }
    }

    private static func editorShellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) throws -> String {
        var processEnvironment = environment ?? appChildProcessEnvironment()
        for key in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] {
            processEnvironment.removeValue(forKey: key)
        }
        let result = try BoundedProcess.run(
            executable: executable,
            arguments: arguments,
            environment: processEnvironment,
            workingDirectory: "/"
        )
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        let stderr = String(decoding: result.stderr, as: UTF8.self)
        switch result.outcome {
        case .exit(0):
            return stdout
        case .exit(let status):
            throw TerminalTmuxCommandError(executable: executable, arguments: arguments, status: status, stderr: stderr)
        case .timeout:
            throw TerminalTmuxCommandError(executable: executable, arguments: arguments, status: -1, stderr: "timed out")
        case .capped:
            throw TerminalTmuxCommandError(executable: executable, arguments: arguments, status: -1, stderr: "output exceeded 1 MiB")
        }
    }

    private static func logListClientsFailure(tmuxPath: String, error: Error) {
        logLock.lock()
        defer { logLock.unlock() }
        guard !didLogListClientsFailure else {
            return
        }
        didLogListClientsFailure = true
        let status: String
        let stderr: String
        if let commandError = error as? TerminalTmuxCommandError {
            status = "\(commandError.status)"
            stderr = commandError.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            status = "run-error"
            stderr = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        terminalDebugLog("listClients failed tmuxPath=\(tmuxPath) status=\(status) stderr=\(stderr.isEmpty ? "<empty>" : stderr) appEnv=\(appProcessTmuxEnvironmentSummary())")
    }

    private static func appProcessTmuxEnvironmentSummary() -> String {
        ["TMUX", "TMUX_TMPDIR", "TMPDIR", "HOME"]
            .map { "\($0)=\(terminalDebugValue(getenvString($0)))" }
            .joined(separator: " ")
    }

    private static func getenvString(_ key: String) -> String? {
        guard let value = getenv(key) else {
            return nil
        }
        return String(cString: value)
    }
}

struct TerminalTmuxCommandError: LocalizedError {
    let executable: String
    let arguments: [String]
    let status: Int32
    let stderr: String

    var errorDescription: String? {
        let command = ([executable] + arguments).joined(separator: " ")
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "\(command) exited \(status)" : "\(command) exited \(status): \(detail)"
    }
}
