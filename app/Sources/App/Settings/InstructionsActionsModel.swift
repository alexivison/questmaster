import Combine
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

/// What the instructions rows of a page do, for the General page and a project's page alike. The rows' text lives in the
/// `InstructionsEditorStore` (it outlives the page, so unsaved text survives leaving it); this model runs a row's parts: the field
/// takes the keys, Save, Revert and the conflict's two choices go to the store, Open in editor opens the slot in the attached
/// session's terminal, and Clear or Reset removes its file once the confirmation is answered. The slots' states read the runtime
/// snapshot, so each change shows as the tracker reports it. The rules that build a request are in Core.
@MainActor
final class InstructionsActionsModel: ObservableObject {
    @Published var errorMessage: String?
    /// The Clear or Reset confirmation, a child modal over the page until it is answered.
    @Published var confirmation: InstructionsRemoveConfirmation?
    /// True from a send until its reply, so a second press can't open a second editor window or send a second removal.
    @Published private(set) var isBusy = false
    /// The row whose text field takes typed text: Return or a click began it, and Esc, a navigation key or a click elsewhere
    /// ends it.
    @Published private(set) var typing: InstructionsAudience?
    /// A change to a row's value focuses that row's text field.
    @Published private(set) var focusNonces: [InstructionsAudience: Int] = [:]
    /// Closes Settings once the editor's window is open, so the terminal shows it. The sheet sets it.
    var onEditorOpened: (() -> Void)?
    /// A removal was accepted: the page moves its focus off the Clear action that is gone.
    var onRemoved: ((InstructionsAudience) -> Void)?

    let store: InstructionsEditorStore
    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending
    private var storeChanges: AnyCancellable?

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending, store: InstructionsEditorStore) {
        self.runtime = runtime
        self.mutationClient = mutationClient
        self.store = store
        storeChanges = store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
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

    // MARK: What a row shows

    func state(of audience: InstructionsAudience, scope: InstructionsScope) -> InstructionsEditorState {
        store.state(of: InstructionsSlot(scope: scope, audience: audience))
    }

    /// The row as the page draws it. Whether it has a file is what was read, until the first read comes back the snapshot's.
    func row(_ audience: InstructionsAudience, scope: InstructionsScope) -> InstructionsSlotRow {
        InstructionsSlotRow(
            audience: audience,
            scope: scope,
            hasFile: state(of: audience, scope: scope).hasFile ?? presence(of: scope).hasFile(audience)
        )
    }

    /// The row's parts now: its field, then the buttons its state offers.
    func parts(of audience: InstructionsAudience, scope: InstructionsScope) -> [InstructionsPart] {
        state(of: audience, scope: scope).parts(
            hasFile: presence(of: scope).hasFile(audience),
            canOpenEditor: editAvailability(of: scope).isAvailable
        )
    }

    /// A page showed its rows: their text is read, or read again if its file changed.
    func show(_ scope: InstructionsScope) {
        store.show(scope)
    }

    // MARK: Running a part

    /// Runs a row's part: the field takes the keys, a button acts.
    func perform(_ part: InstructionsPart, audience: InstructionsAudience, scope: InstructionsScope, projectName: String?) {
        let slot = InstructionsSlot(scope: scope, audience: audience)
        switch part {
        case .field:
            beginTyping(audience)
        case .revert:
            errorMessage = nil
            store.revert(slot)
        case .save:
            errorMessage = nil
            store.save(slot)
        case .loadFile:
            store.loadFile(slot)
        case .overwrite:
            store.overwrite(slot)
        case .remove:
            requestRemove(audience, scope: scope, projectName: projectName)
        case .openEditor:
            edit(audience, scope: scope)
        }
    }

    /// ⌘S: saves the slot when it can be saved.
    func save(_ audience: InstructionsAudience, scope: InstructionsScope) {
        errorMessage = nil
        store.save(InstructionsSlot(scope: scope, audience: audience))
    }

    /// The field's text changed.
    func setText(_ text: String, audience: InstructionsAudience, scope: InstructionsScope) {
        store.edit(InstructionsSlot(scope: scope, audience: audience), text: text)
    }

    func beginTyping(_ audience: InstructionsAudience) {
        typing = audience
        focusNonces[audience, default: 0] += 1
    }

    /// The field lost the keys, or a key or click left it.
    func endTyping() {
        typing = nil
    }

    /// The text field gained or lost the keyboard on its own, as a click does.
    func fieldFocusChanged(_ audience: InstructionsAudience, editing: Bool) {
        if editing {
            typing = audience
        } else if typing == audience {
            typing = nil
        }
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
        guard !isBusy, confirmation == nil, row(audience, scope: scope).hasFile else {
            return
        }
        errorMessage = nil
        confirmation = InstructionsRemoveConfirmation(
            scope: scope,
            audience: audience,
            spec: DestructiveConfirmation.removeInstructions(row: InstructionsSlotRow(audience: audience, scope: scope, hasFile: true), projectName: projectName)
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
            send(mutation) { [weak self] in
                self?.store.didRemove(InstructionsSlot(scope: request.scope, audience: request.audience))
                self?.onRemoved?(request.audience)
            }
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
