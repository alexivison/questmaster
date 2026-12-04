import QuestmasterCore
import SwiftUI

/// The hand-off limit the Session health section shows and saves. It reads the tracker snapshot's limit and sends
/// `health.settings` for each change. A change shows at once and holds until the tracker reports it, so keys pressed in a
/// row step from the value already shown; a failed save puts the saved value back and names the error.
@MainActor
final class SessionHealthSettingsModel: ObservableObject {
    @Published var errorMessage: String?
    /// The value a change has shown and the tracker has not reported yet.
    @Published private var pending: Int?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending
    private var requestSequence = 0

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        self.runtime = runtime
        self.mutationClient = mutationClient
    }

    /// The limit shown: a change in flight, else the tracker's.
    var limit: Int {
        pending ?? runtime.snapshot.tracker.healthLimitTokens
    }

    /// h and l, and the buttons: the next step in the direction, saved. At the ends nothing changes, so nothing is sent.
    func step(_ delta: Int) {
        let next = HealthLimitSetting.stepped(from: limit, by: delta)
        guard next != limit else {
            return
        }
        do {
            let request = try ServeMutationRequests.healthSettings(contextLimitTokens: next)
            errorMessage = nil
            pending = next
            requestSequence += 1
            let sequence = requestSequence
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.requestSequence == sequence, case .failure(let error) = result else {
                        return
                    }
                    self.pending = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
