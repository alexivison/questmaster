import Combine
import QuestmasterCore
import SwiftUI

/// The editors of every instructions slot the app has shown, kept for as long as the app runs: unsaved text survives leaving the
/// page or closing Settings. Each slot's decisions are `InstructionsEditorState`'s; this store sends the requests, feeds the
/// replies back, and watches the snapshot's revs so a change to a file made elsewhere (an agent through the skill or the CLI,
/// or the `$EDITOR` window) refreshes a clean field or raises a conflict over unsaved text.
@MainActor
final class InstructionsEditorStore: ObservableObject {
    @Published private(set) var states: [InstructionsSlot: InstructionsEditorState] = [:]

    private let runtime: RuntimeStore
    private let client: ServeMutationSending
    private var observation: RuntimeStoreObservation?
    /// A Save all in flight: the slots it covers, and what runs once none of them is still saving.
    private var saveAllSlots: [InstructionsSlot] = []
    private var saveAllCompletion: (() -> Void)?

    init(runtime: RuntimeStore, client: ServeMutationSending) {
        self.runtime = runtime
        self.client = client
        observation = runtime.observe { [weak self] in
            MainActor.assumeIsolated { self?.snapshotChanged() }
        }
    }

    func state(of slot: InstructionsSlot) -> InstructionsEditorState {
        states[slot] ?? InstructionsEditorState()
    }

    // MARK: Loading

    /// A page showed its slots: each is read the first time, and again if its file changed since it was read.
    func show(_ scope: InstructionsScope) {
        for audience in scope.audiences {
            let slot = InstructionsSlot(scope: scope, audience: audience)
            update(slot) { $0.observe(rev: self.observedRev(of: slot)) }
            readIfNeeded(slot, initial: true)
        }
    }

    /// The snapshot moved: every slot already read learns its file's rev, and one whose file changed is read again.
    private func snapshotChanged() {
        for slot in Array(states.keys) {
            let rev = observedRev(of: slot)
            update(slot) { $0.observe(rev: rev) }
            readIfNeeded(slot, initial: false)
        }
    }

    /// The snapshot's rev of a slot's file, "" for no file. A project the tracker no longer lists has none.
    private func observedRev(of slot: InstructionsSlot) -> String {
        let tracker = runtime.snapshot.tracker
        switch slot.scope {
        case .general:
            return tracker.instructionsRevs.rev(slot.audience)
        case .project(let id):
            return tracker.projects.first { $0.id == id }?.instructionsRevs.rev(slot.audience) ?? ""
        }
    }

    private func readIfNeeded(_ slot: InstructionsSlot, initial: Bool) {
        if state(of: slot).needsRead(initial: initial) {
            read(slot)
        }
    }

    private func read(_ slot: InstructionsSlot) {
        let request: ServeMutationRequest
        do {
            request = try ServeMutationRequests.instructionsRead(audience: slot.audience.rawValue, projectID: slot.scope.projectID)
        } catch {
            update(slot) { $0.error = error.localizedDescription }
            return
        }
        update(slot) { $0.beginLoad() }
        client.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                let content = result.flatMap { ack in Result { try ack.decoded(InstructionsContent.self) } }
                self.update(slot) { $0.finishLoad(content) }
                // The file may have changed again while this read was in flight.
                self.readIfNeeded(slot, initial: false)
            }
        }
    }

    // MARK: Editing

    /// The field's text changed.
    func edit(_ slot: InstructionsSlot, text: String) {
        update(slot) { $0.edit(text) }
    }

    /// Drops the unsaved text.
    func revert(_ slot: InstructionsSlot) {
        update(slot) { $0.revert() }
    }

    /// Saves the unsaved text over the rev it was read at.
    func save(_ slot: InstructionsSlot) {
        var request: InstructionsSaveRequest?
        update(slot) { request = $0.beginSave() }
        if let request {
            send(request, for: slot)
        }
    }

    /// Saves every slot in `slots` that can be saved (a conflicted, over-limit or invalid one is left as it is), and runs
    /// `completion` once every request sent has been answered.
    func saveAll(_ slots: [InstructionsSlot], completion: @escaping () -> Void) {
        for slot in slots where InstructionsDrafts.savable(state(of: slot)) {
            save(slot)
        }
        saveAllSlots = slots
        saveAllCompletion = completion
        finishSaveAllIfIdle()
    }

    private func finishSaveAllIfIdle() {
        guard let completion = saveAllCompletion, !saveAllSlots.contains(where: { state(of: $0).isSaving }) else {
            return
        }
        saveAllCompletion = nil
        saveAllSlots = []
        completion()
    }

    /// A conflict's first choice: take the file's text.
    func loadFile(_ slot: InstructionsSlot) {
        update(slot) { $0.loadFileText() }
    }

    /// A conflict's second choice: save the unsaved text over the file's.
    func overwrite(_ slot: InstructionsSlot) {
        var request: InstructionsSaveRequest?
        update(slot) { request = $0.beginOverwrite() }
        if let request {
            send(request, for: slot)
        }
    }

    /// The slot's file was removed (Clear or Reset was accepted): the unsaved text is dropped and the slot is read again.
    func didRemove(_ slot: InstructionsSlot) {
        update(slot) {
            $0.didRemove()
            $0.observe(rev: observedRev(of: slot))
        }
        read(slot)
    }

    private func send(_ save: InstructionsSaveRequest, for slot: InstructionsSlot) {
        let request: ServeMutationRequest
        do {
            request = try ServeMutationRequests.instructionsWrite(
                audience: slot.audience.rawValue,
                projectID: slot.scope.projectID,
                text: save.text,
                baseRev: save.baseRev
            )
        } catch {
            update(slot) { _ = $0.finishSave(save, result: .failure(error)) }
            return
        }
        client.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                let reply = result.flatMap { ack in Result { try ack.decoded(InstructionsWriteReply.self) } }
                var conflicted = false
                self.update(slot) { conflicted = $0.finishSave(save, result: reply) }
                if conflicted {
                    // The file changed under the save: read it, which raises the conflict over the unsaved text.
                    self.read(slot)
                } else {
                    self.readIfNeeded(slot, initial: false)
                }
                self.finishSaveAllIfIdle()
            }
        }
    }

    private func update(_ slot: InstructionsSlot, _ change: (inout InstructionsEditorState) -> Void) {
        var next = state(of: slot)
        change(&next)
        if states[slot] != next {
            states[slot] = next
        }
    }
}
