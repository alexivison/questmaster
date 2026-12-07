import QuestmasterCore
import SwiftUI

/// One of the Session health section's two value stops.
enum HealthStop: Equatable {
    /// The hand-off limit: the size of one full context.
    case limit
    /// The budget: how many full contexts a conversation may spend.
    case budget
}

/// The hand-off limit and budget the Session health section shows and saves. It reads the tracker snapshot's values and sends
/// `health.settings` for each change. A change shows at once and holds until the tracker reports it, so keys pressed in a
/// row step from the value already shown; a failed save puts the saved value back and names the error.
@MainActor
final class SessionHealthSettingsModel: ObservableObject {
    @Published var errorMessage: String?
    /// The values a change has shown and the tracker has not reported yet.
    @Published private var pendingLimit: Int?
    @Published private var pendingBudget: Int?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending
    private var limitSequence = 0
    private var budgetSequence = 0

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        self.runtime = runtime
        self.mutationClient = mutationClient
    }

    /// The limit shown: a change in flight, else the tracker's.
    var limit: Int {
        pendingLimit ?? runtime.snapshot.tracker.healthLimitTokens
    }

    /// The budget shown, in full contexts: a change in flight, else the tracker's.
    var budget: Int {
        pendingBudget ?? runtime.snapshot.tracker.healthBudgetContexts
    }

    /// The value a stop shows.
    func value(of stop: HealthStop) -> Int {
        stop == .limit ? limit : budget
    }

    /// The value a step from the stop's own value would save, or the value itself at the ends.
    func stepped(_ stop: HealthStop, by delta: Int) -> Int {
        switch stop {
        case .limit: HealthLimitSetting.stepped(from: limit, by: delta)
        case .budget: HealthBudgetSetting.stepped(from: budget, by: delta)
        }
    }

    /// h and l, and the buttons: the next step in the direction, saved. At the ends nothing changes, so nothing is sent.
    func step(_ stop: HealthStop, _ delta: Int) {
        let next = stepped(stop, by: delta)
        guard next != value(of: stop) else {
            return
        }
        do {
            let request: ServeMutationRequest
            switch stop {
            case .limit: request = try ServeMutationRequests.healthSettings(contextLimitTokens: next)
            case .budget: request = try ServeMutationRequests.healthSettings(budgetContexts: next)
            }
            errorMessage = nil
            let sequence: Int
            switch stop {
            case .limit:
                pendingLimit = next
                limitSequence += 1
                sequence = limitSequence
            case .budget:
                pendingBudget = next
                budgetSequence += 1
                sequence = budgetSequence
            }
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, case .failure(let error) = result, self.isLatest(sequence, of: stop) else {
                        return
                    }
                    switch stop {
                    case .limit: self.pendingLimit = nil
                    case .budget: self.pendingBudget = nil
                    }
                    self.errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func isLatest(_ sequence: Int, of stop: HealthStop) -> Bool {
        sequence == (stop == .limit ? limitSequence : budgetSequence)
    }
}
