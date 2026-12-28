import Foundation
import QuestmasterCore

/// Runs the reads `DashboardStore` asks for. The store decides what to read; this only carries each request to the daemon
/// socket and hands the response back, chaining the follow-up it returns.
@MainActor
final class DashboardController {
    private let store: DashboardStore
    private let client: () -> UnixSocketMutationClient?
    private let showToast: (String) -> Void
    private let showError: (String) -> Void
    private let showSuccess: (String) -> Void

    init(
        store: DashboardStore, client: @escaping () -> UnixSocketMutationClient?, showToast: @escaping (String) -> Void,
        showError: @escaping (String) -> Void, showSuccess: @escaping (String) -> Void
    ) {
        self.store = store
        self.client = client
        self.showToast = showToast
        self.showError = showError
        self.showSuccess = showSuccess
        store.pause.onRequest = { [weak self] request, mutation in self?.pause(request, mutation) }
        store.onMessageRequest = { [weak self] request in self?.pull(request) }
        store.onConversationRequest = { [weak self] request in self?.pull(request) }
        store.onSendRequest = { [weak self] sessionID, request in self?.send(request, to: sessionID) }
        store.onAnswerRequest = { [weak self] sessionID, promptID, request in self?.answer(request, for: sessionID, promptID: promptID) }
        store.usageRefresh.onRequest = { [weak self] request in self?.refreshUsage(request) }
        store.compose.onStatus = { serial, lifetime in
            DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak store] in
                store?.compose.expire(serial: serial)
            }
        }
    }

    func sync(tracker: TrackerSnapshot, isVisible: Bool, attachedSessionID: String?) {
        let requests = store.sync(
            repos: tracker.repos, projects: tracker.projects, quests: tracker.quests, usageLimits: tracker.usageLimits, isVisible: isVisible,
            attachedSessionID: attachedSessionID
        )
        requests.feeds.forEach(pull)
        requests.pullRequests.forEach(pull)
    }

    /// Sends the user's message to a session (`session.send`) and hands the outcome to the field's store: the daemon's reply says whether it
    /// went (accepted, submitted) or was held; a failed send is an outcome too.
    private func send(_ request: ServeMutationRequest, to sessionID: String) {
        guard let client = client() else {
            store.compose.finish(sessionID: sessionID, result: .failure(ServeClientError.connect("no daemon client")))
            return
        }
        client.send(request) { [weak self] result in
            let outcome = result.flatMap { ack in Result { try ack.decoded(SessionSendPayload.self) } }
            Task { @MainActor in
                self?.store.compose.finish(sessionID: sessionID, result: outcome)
            }
        }
    }

    /// Answers a master's prompt (`prompt.answer`) and hands the reply to the store: `accepted`, or why nothing was delivered.
    private func answer(_ request: ServeMutationRequest, for sessionID: String, promptID: String) {
        guard let client = client() else {
            store.receivePromptAnswer(sessionID: sessionID, promptID: promptID, result: .failure(ServeClientError.connect("no daemon client")))
            return
        }
        client.send(request) { [weak self] result in
            let reply = result.flatMap { ack in Result { try ack.decoded(PromptAnswerPayload.self) } }
            Task { @MainActor in
                self?.store.receivePromptAnswer(sessionID: sessionID, promptID: promptID, result: reply)
            }
        }
    }

    /// Stops a session's running turn (`session.interrupt`). What was refused, unconfirmed or failed goes in the mutation error banner; a
    /// message about stopped turns alone goes in a toast.
    private func pause(_ request: DashboardPauseRequest, _ mutation: ServeMutationRequest) {
        guard let client = client() else {
            finishPause(request, .failure(ServeClientError.connect("no daemon client")))
            return
        }
        client.send(mutation) { [weak self] result in
            let reply = result.flatMap { ack in Result { try ack.decoded(SessionInterruptPayload.self) } }
            Task { @MainActor in
                self?.finishPause(request, reply)
            }
        }
    }

    private func finishPause(_ request: DashboardPauseRequest, _ result: Result<SessionInterruptPayload, Error>) {
        guard let notice = store.finishPause(request, result: result) else {
            return
        }
        (notice.isSuccess ? showSuccess : showError)(notice.text)
    }

    private func refreshUsage(_ request: ServeMutationRequest) {
        guard let client = client() else {
            finishUsageRefresh(.failure(ServeClientError.connect("no daemon client")))
            return
        }
        client.send(request) { [weak self] result in
            Task { @MainActor in
                self?.finishUsageRefresh(result.map { _ in })
            }
        }
    }

    private func finishUsageRefresh(_ result: Result<Void, Error>) {
        if let message = store.usageRefresh.finish(result) {
            showToast(message)
        }
    }

    private func pull(_ request: LastMessageRequest) {
        guard let client = client() else {
            store.fail(request, error: ServeClientError.connect("no daemon client"))
            return
        }
        client.fetchLastMessage(request) { [weak self] result in
            Task { @MainActor in
                guard let self else {
                    return
                }
                switch result {
                case .success(let payload): self.store.receive(payload, for: request)
                case .failure(let error): self.store.fail(request, error: error)
                }
            }
        }
    }

    private func pull(_ request: ConversationRequest) {
        guard let client = client() else {
            store.fail(request, error: ServeClientError.connect("no daemon client"))
            return
        }
        client.fetchConversation(request) { [weak self] result in
            Task { @MainActor in
                guard let self else {
                    return
                }
                switch result {
                case .success(let payload): self.store.receive(payload, for: request)
                case .failure(let error): self.store.fail(request, error: error)
                }
            }
        }
    }

    private func pull(_ request: WorkerFeedRequest) {
        guard let client = client() else {
            store.fail(request)
            return
        }
        client.fetchWorkerFeed(request) { [weak self] result in
            Task { @MainActor in
                self?.finish(request, result)
            }
        }
    }

    private func finish(_ request: WorkerFeedRequest, _ result: Result<WorkerFeedPayload, Error>) {
        switch result {
        case .success(let payload):
            if let followUp = store.receive(payload, for: request) {
                pull(followUp)
            }
        case .failure:
            store.fail(request)
        }
    }

    private func pull(_ request: PullRequestsRequest) {
        guard let client = client() else {
            if let followUp = store.fail(error: ServeClientError.connect("no daemon client"), for: request) {
                pull(followUp)
            }
            return
        }
        client.fetchPullRequests(request) { [weak self] result in
            Task { @MainActor in
                self?.finish(request, result)
            }
        }
    }

    private func finish(_ request: PullRequestsRequest, _ result: Result<[PullRequestRow], Error>) {
        let followUp: PullRequestsRequest?
        switch result {
        case .success(let rows):
            followUp = store.apply(rows, for: request)
        case .failure(let error):
            followUp = store.fail(error: error, for: request)
        }
        if let followUp {
            pull(followUp)
        }
    }
}
