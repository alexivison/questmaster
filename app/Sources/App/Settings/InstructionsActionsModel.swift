import QuestmasterCore
import SwiftUI

/// A Clear or Reset awaiting its answer: the slot it would remove, and the confirmation that names it. The sheet presents it as
/// an in-window modal, and each request is its own entry, so a second one is never mistaken for the first.
struct InstructionsRemoveConfirmation: Identifiable {
    let id = UUID()
    let scope: InstructionsScope
    let audience: InstructionsAudience
    let spec: DestructiveConfirmation
}

/// What the instructions rows of a page do, for the General page and each project's page alike: Edit opens the slot in the
/// attached session's editor, and Clear or Reset removes its file once the confirmation is answered. The slots' states read
/// the runtime snapshot, so each change shows as the tracker reports it. The rules that build a request are in Core.
@MainActor
final class InstructionsActionsModel: ObservableObject {
    @Published var errorMessage: String?
    /// The Clear or Reset confirmation, a child modal over the page until it is answered.
    @Published var confirmation: InstructionsRemoveConfirmation?
    /// True from a send until its reply, so a second press can't open a second editor window or send a second removal.
    @Published private(set) var isBusy = false
    /// Closes Settings once the editor's window is open, so the terminal shows it. The sheet sets it.
    var onEditorOpened: (() -> Void)?
    /// A removal was accepted: the page moves its focus off the Clear action that is gone.
    var onRemoved: ((InstructionsAudience) -> Void)?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        self.runtime = runtime
        self.mutationClient = mutationClient
    }

    /// The slots of a scope that have a file, from the snapshot. A project the tracker no longer lists has none.
    func presence(of scope: InstructionsScope) -> InstructionsPresence {
        switch scope {
        case .general:
            return runtime.snapshot.tracker.instructions
        case .project(let id):
            return runtime.snapshot.tracker.projects.first { $0.id == id }?.instructions ?? .none
        }
    }

    /// Edit's availability for a scope and the attached session.
    func editAvailability(of scope: InstructionsScope) -> InstructionsEditAvailability {
        InstructionsEdit.availability(
            scope: scope,
            attachedSessionID: runtime.avatarAttachedSessionID,
            sessions: runtime.snapshot.tracker.repos.flatMap(\.sessions)
        )
    }

    /// Opens a slot's instructions in the attached session's terminal, then closes Settings so the editor's window shows. A
    /// failure shows in the sheet's error row.
    func edit(_ audience: InstructionsAudience, scope: InstructionsScope) {
        guard case .available(let target) = editAvailability(of: scope), !isBusy else {
            return
        }
        errorMessage = nil
        do {
            let request = try ServeMutationRequests.instructionsEdit(audience: audience.rawValue, projectID: target.projectID, sessionID: target.sessionID)
            send(request) { [weak self] in self?.onEditorOpened?() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Clear or Reset: asks first, in the standard confirmation that names the slot. A slot with no file has nothing to
    /// remove. Nothing is sent until the confirmation is answered.
    func requestRemove(_ audience: InstructionsAudience, scope: InstructionsScope, projectName: String?) {
        guard !isBusy, confirmation == nil, presence(of: scope).hasFile(audience) else {
            return
        }
        errorMessage = nil
        let row = InstructionsSlotRow(audience: audience, scope: scope, hasFile: true)
        confirmation = InstructionsRemoveConfirmation(
            scope: scope,
            audience: audience,
            spec: DestructiveConfirmation.removeInstructions(row: row, projectName: projectName)
        )
    }

    /// The confirmation's answer. Confirmed sends the removal: a refused one shows its reason in the error row.
    func finishRemove(_ request: InstructionsRemoveConfirmation, confirmed: Bool) {
        confirmation = nil
        guard confirmed, !isBusy else {
            return
        }
        errorMessage = nil
        do {
            let mutation = try ServeMutationRequests.instructionsReset(audience: request.audience.rawValue, projectID: request.scope.projectID)
            send(mutation) { [weak self] in self?.onRemoved?(request.audience) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send(_ request: ServeMutationRequest, onSuccess: @escaping () -> Void) {
        isBusy = true
        mutationClient.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.isBusy = false
                switch result {
                case .success:
                    onSuccess()
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
