import Foundation
import QuestmasterCore

/// Owns the serve-mutation and terminal-activation orchestration. The decision/control
/// flow lives here over the `ServeMutationSending`
/// protocol and `RuntimeStore`; AppKit-bound side-effects (driving the terminal host,
/// rendering, surfacing failures) are injected as closures via `Dependencies`.
@MainActor
final class SessionCoordinator {
    struct Dependencies {
        /// Switches the embedded terminal foreground session.
        let switchTerminal: (_ sessionID: String, _ completion: ((Bool) -> Void)?) -> Void
        /// Surfaces a mutation failure banner.
        let showMutationFailure: (_ label: String, _ errorDescription: String) -> Void
        /// Takes the ended-session icon off the terminal pane.
        let clearTerminalEnded: () -> Void
        /// Puts the ended-session icon on the terminal pane: only once the viewed session is deleted with nowhere to go.
        let showTerminalEnded: () -> Void
        /// Drives the dock / terminal chrome / navigation refresh.
        let render: () -> Void
        var didContinueSession: (String) -> Void = { _ in }
        /// Puts the attach veil over the terminal pane while a headless worker switches to its TUI, and takes it off.
        var showTerminalVeil: () -> Void = {}
        var hideTerminalVeil: () -> Void = {}
        /// Moves the keys to the terminal.
        var focusTerminal: () -> Void = {}
        /// Runs the block on the main queue after the delay: the veil's timeout.
        var after: (_ delay: TimeInterval, _ block: @escaping @MainActor () -> Void) -> Void = { delay, block in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                block()
            }
        }
        /// Records a switch that did not reach the TUI.
        var logFailure: (String) -> Void = { NSLog("Questmaster: %@", $0) }
    }

    /// An explicit jump to a headless worker, between sending its `tui` mutation and showing the worker.
    private struct PendingTUISwitch {
        let token: Int
        var gate: HeadlessJumpGate
        /// The worker is stopped, so the mutation starts it again as a TUI.
        let restarting: Bool
        let completion: (Bool) -> Void
        var observation: RuntimeStoreObservation?
    }

    private let store: RuntimeStore
    private let mutationClient: ServeMutationSending?
    private let dependencies: Dependencies
    private var pendingSwitch: PendingTUISwitch?
    private var switchCount = 0
    /// The switch whose veil is up, so a late settle of an older one cannot take a newer one's veil off.
    private var veilOwner: Int?

    init(store: RuntimeStore, mutationClient: ServeMutationSending?, dependencies: Dependencies) {
        self.store = store
        self.mutationClient = mutationClient
        self.dependencies = dependencies
    }

    func sendMutation(
        _ request: ServeMutationRequest,
        label: String,
        switchToSessionID: String? = nil,
        switchBeforeMutation: Bool = false,
        switchBeforeMutationIntent: TrackerActivationIntent = .switchSession,
        clearTerminalOnSuccess: Bool = false,
        onSuccess: (() -> Void)? = nil
    ) {
        let attachedBeforeMutation = store.currentTerminalSessionID
        if switchToSessionID != nil {
            cancelPendingSwitch()
        }
        if switchBeforeMutation, let switchToSessionID {
            // Switching to a replacement is best effort once Delete is confirmed.
            let isDelete = request.method == "delete"
            activateTerminalSession(
                switchToSessionID,
                intent: switchBeforeMutationIntent,
                reportContinueFailure: !isDelete
            ) { [weak self] activated in
                guard let self, activated || isDelete else {
                    return
                }
                let clearOriginalTerminal = !activated && self.store.currentTerminalSessionID == attachedBeforeMutation
                self.sendMutation(
                    request,
                    label: label,
                    clearTerminalOnSuccess: clearTerminalOnSuccess || clearOriginalTerminal,
                    onSuccess: onSuccess
                )
            }
            return
        }

        guard let mutationClient else {
            dependencies.showMutationFailure(label, "serve mutation client is not configured")
            dependencies.render()
            return
        }

        dependencies.render()
        mutationClient.send(request) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    if request.method == "continue", let sessionID = request.data["session_id"] {
                        self?.dependencies.didContinueSession(sessionID)
                    }
                    if let switchToSessionID {
                        self?.dependencies.switchTerminal(switchToSessionID, nil)
                    }
                    if let self {
                        let stillAttached = self.store.currentTerminalSessionID == attachedBeforeMutation
                        if self.shouldClearTerminal(after: request, clearTerminalOnSuccess: clearTerminalOnSuccess && stillAttached) {
                            self.showTerminalSessionEnded()
                        }
                    }
                    onSuccess?()
                case .failure(let error):
                    self?.dependencies.showMutationFailure(label, error.localizedDescription)
                }
                self?.dependencies.render()
            }
        }
    }

    func activateTerminalSession(
        _ sessionID: String,
        intent: TrackerActivationIntent,
        reportContinueFailure: Bool = true,
        completion: @escaping (Bool) -> Void
    ) {
        cancelPendingSwitch()
        switch intent {
        case .switchSession:
            dependencies.switchTerminal(sessionID, completion)
        case .continueSession:
            let failContinue: (String) -> Void = { [weak self] description in
                if reportContinueFailure {
                    self?.dependencies.showMutationFailure("continue \(sessionID)", description)
                    self?.dependencies.render()
                }
                completion(false)
            }
            do {
                let request = try ServeMutationRequests.`continue`(sessionID: sessionID)
                guard let mutationClient else {
                    failContinue("serve mutation client is not configured")
                    return
                }
                dependencies.render()
                mutationClient.send(request) { [weak self] result in
                    DispatchQueue.main.async {
                        switch result {
                        case .success:
                            self?.dependencies.didContinueSession(sessionID)
                            self?.dependencies.switchTerminal(sessionID, completion)
                        case .failure(let error):
                            failContinue(error.localizedDescription)
                        }
                    }
                }
            } catch {
                failContinue(error.localizedDescription)
            }
        }
    }

    /// An explicit jump to a headless worker, attached or not: sends the `tui` mutation under the terminal veil, keeps
    /// the veil up until the worker's row reports its TUI (or the mutation fails, or `HeadlessJumpGate.timeout`
    /// passes), then shows the worker as any jump does. A stopped worker is started again as a TUI by the same
    /// mutation, and attached afresh. A failure or timeout is logged and the worker shows as it is. Any later jump
    /// supersedes this one. `completion` gets whether the worker is now attached.
    func switchToTUI(_ sessionID: String, completion: @escaping (Bool) -> Void) {
        cancelPendingSwitch()
        switchCount += 1
        let token = switchCount
        let row = store.snapshot.tracker.repos.lazy.flatMap(\.sessions).first { $0.id == sessionID }
        pendingSwitch = PendingTUISwitch(
            token: token,
            gate: HeadlessJumpGate(sessionID: sessionID),
            restarting: row.map(HeadlessJump.restartsOnSwitch) ?? false,
            completion: completion
        )
        pendingSwitch?.observation = store.observe { [weak self] in self?.evaluateSwitch(token) }
        veilOwner = token
        dependencies.showTerminalVeil()
        dependencies.after(HeadlessJumpGate.timeout) { [weak self] in
            guard self?.pendingSwitch?.token == token else {
                return
            }
            self?.pendingSwitch?.gate.expire()
            self?.evaluateSwitch(token)
        }
        do {
            let request = try ServeMutationRequests.tui(sessionID: sessionID)
            guard let mutationClient else {
                throw ServeClientError.protocolError("serve mutation client is not configured")
            }
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard self?.pendingSwitch?.token == token else {
                        return
                    }
                    switch result {
                    case .success:
                        self?.pendingSwitch?.gate.mutationSucceeded()
                    case .failure(let error):
                        self?.pendingSwitch?.gate.mutationFailed(error.localizedDescription)
                    }
                    self?.evaluateSwitch(token)
                }
            }
        } catch {
            pendingSwitch?.gate.mutationFailed(error.localizedDescription)
            evaluateSwitch(token)
        }
    }

    /// An explicit activation of the session that is already attached (a click, Return or ⌘1-9 on it) only moves the
    /// keys to the terminal. Like any later jump it supersedes a waiting headless jump: the user chose to stay.
    func focusCurrentSession() {
        cancelPendingSwitch()
        dependencies.focusTerminal()
    }

    private func evaluateSwitch(_ token: Int) {
        guard let pending = pendingSwitch, pending.token == token else {
            return
        }
        let rows = Array(store.snapshot.tracker.repos.lazy.flatMap(\.sessions))
        let outcome = pending.gate.outcome(in: rows)
        guard outcome != .waiting else {
            return
        }
        pending.observation?.cancel()
        pendingSwitch = nil
        let sessionID = pending.gate.sessionID
        if let failure = outcome.failureDescription {
            dependencies.logFailure("switching \(sessionID) to its TUI: \(failure)")
        }
        guard outcome.showsSession else {
            lowerVeil(of: token)
            dependencies.render()
            pending.completion(false)
            return
        }
        if pending.restarting {
            dependencies.didContinueSession(sessionID)
        } else if store.currentTerminalSessionID == sessionID {
            lowerVeil(of: token)
            dependencies.focusTerminal()
            pending.completion(true)
            return
        }
        dependencies.switchTerminal(sessionID) { [weak self] attached in
            self?.lowerVeil(of: token)
            pending.completion(attached)
        }
    }

    private func cancelPendingSwitch() {
        guard let pending = pendingSwitch else {
            return
        }
        pending.observation?.cancel()
        pendingSwitch = nil
        lowerVeil(of: pending.token)
        pending.completion(false)
    }

    private func lowerVeil(of token: Int) {
        guard veilOwner == token else {
            return
        }
        veilOwner = nil
        dependencies.hideTerminalVeil()
    }

    func startShellSession(configWorkingDirectory: String, homeDirectory: String) {
        cancelPendingSwitch()
        let plan = NewTerminalLogic.plan(
            selectedWorktreePath: selectedWorktreePath(),
            configWorkingDirectory: configWorkingDirectory,
            homeDirectory: homeDirectory
        )

        do {
            let request = try ServeMutationRequests.startShell(cwd: plan.cwd, title: plan.title)
            guard let mutationClient else {
                dependencies.showMutationFailure("New Terminal", "serve mutation client is not configured")
                dependencies.render()
                return
            }
            dependencies.render()
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let ack):
                        guard let sessionID = cleanSessionID(ack.sessionID) else {
                            self?.dependencies.showMutationFailure("New Terminal", "serve response missing session id")
                            self?.dependencies.render()
                            return
                        }
                        self?.store.setCurrentTerminalSessionID(sessionID)
                        self?.dependencies.clearTerminalEnded()
                        self?.dependencies.switchTerminal(sessionID, nil)
                    case .failure(let error):
                        self?.dependencies.showMutationFailure("New Terminal", error.localizedDescription)
                    }
                    self?.dependencies.render()
                }
            }
        } catch {
            dependencies.showMutationFailure("New Terminal", error.localizedDescription)
            dependencies.render()
        }
    }

    private func shouldClearTerminal(after request: ServeMutationRequest, clearTerminalOnSuccess: Bool) -> Bool {
        if clearTerminalOnSuccess {
            return true
        }
        guard request.method == "delete",
              let deletedID = TerminalSessionChipResolver.cleanSessionID(request.data["session_id"]),
              let currentID = TerminalSessionChipResolver.cleanSessionID(store.currentTerminalSessionID) else {
            return false
        }
        return deletedID == currentID
    }

    private func showTerminalSessionEnded() {
        store.setCurrentTerminalSessionID(nil)
        dependencies.showTerminalEnded()
    }

    private func selectedWorktreePath() -> String? {
        let sessions = store.snapshot.tracker.repos.lazy.flatMap(\.sessions)
        if let currentID = cleanSessionID(store.currentTerminalSessionID),
           let session = sessions.first(where: { cleanSessionID($0.id) == currentID }) {
            return session.worktreePath
        }
        return nil
    }
}
