import Foundation
import QuestmasterCore

/// Runs the reads `DashboardStore` asks for. The store decides what to read; this only carries each request to the daemon
/// socket and hands the response back, chaining the follow-up it returns.
@MainActor
final class DashboardController {
    private let store: DashboardStore
    private let client: () -> UnixSocketMutationClient?

    init(store: DashboardStore, client: @escaping () -> UnixSocketMutationClient?) {
        self.store = store
        self.client = client
        store.onMessageRequest = { [weak self] request in self?.pull(request) }
    }

    func sync(repos: [TrackerRepo], isVisible: Bool, attachedSessionID: String?) {
        let requests = store.sync(repos: repos, isVisible: isVisible, attachedSessionID: attachedSessionID)
        requests.feeds.forEach(pull)
        requests.pullRequests.forEach(pull)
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
