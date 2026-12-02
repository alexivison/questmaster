import QuestmasterCore
import SwiftUI

/// The Memory page's state: the row the keys are on, and the one change in flight. The global switch and the two project lists
/// read the runtime snapshot, so each change shows as the tracker reports it. The rules that build a change are in Core
/// (`MemorySettings`).
@MainActor
final class MemoryPageModel: ObservableObject {
    /// The row the keys are on. It names a row rather than a position, so the highlight stays with a project that moves.
    @Published private(set) var highlighted = MemoryPageRow.globalSwitch
    @Published var errorMessage: String?
    /// True from a send until its reply, so a second press can't send a second change.
    @Published private(set) var isSaving = false

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        self.runtime = runtime
        self.mutationClient = mutationClient
    }

    var lists: MemoryProjectLists {
        MemoryProjectLists(projects: runtime.snapshot.tracker.projects)
    }

    var globalDisabled: Bool {
        runtime.snapshot.tracker.memoryDisabled
    }

    /// The project lists are inactive while the global switch is off: they show dimmed, and a move sends nothing.
    var listsActive: Bool {
        !globalDisabled
    }

    /// The rows top to bottom, the order j and k move through.
    var rows: [MemoryPageRow] {
        lists.rows
    }

    /// The highlighted row is a select, so ← and → reach `cycle`. There is no text field: j and k move the rows.
    var keyContext: ModalKeyContext {
        ModalKeyContext(focus: .select, fieldCount: rows.count, hasTextFields: false, submitting: false, submits: true)
    }

    /// j and k: the row up or down, held inside the rows.
    func moveHighlight(by delta: Int) {
        let rows = rows
        let index = ProjectListCursor.moved(from: rows.firstIndex(of: highlighted) ?? 0, by: delta, count: rows.count)
        highlighted = rows[index]
    }

    /// Return: the highlighted row's change. The global switch flips, and a project moves to the other list.
    func submit() {
        send {
            try MemorySettings.toggleRequest(on: highlighted, in: runtime.snapshot.tracker.projects, globalDisabled: globalDisabled)
        }
    }

    /// Space takes the key Return takes on a row, and consumes it.
    func handleKey(_ press: Keymap.KeyPress) -> Bool {
        guard press.keyCode == 49, press.modifiers.isEmpty else {
            return false
        }
        submit()
        return true
    }

    /// ← and → (h and l): the highlighted project moves to the list the arrow names. The global switch takes no move.
    func cycle(_ delta: Int) {
        send {
            try MemorySettings.moveRequest(from: highlighted, toEnabled: delta > 0, in: runtime.snapshot.tracker.projects, globalDisabled: globalDisabled)
        }
    }

    /// The global switch's click: the row is highlighted, and the feature flips.
    func toggleGlobal() {
        highlighted = .globalSwitch
        send {
            MemorySettings.globalSwitchRequest(memoryDisabled: globalDisabled)
        }
    }

    /// A project's arrow click: the row is highlighted, and the project moves to the list the arrow names.
    func moveProject(_ projectID: String, toEnabled: Bool) {
        highlighted = .project(projectID)
        send {
            try MemorySettings.moveRequest(from: .project(projectID), toEnabled: toEnabled, in: runtime.snapshot.tracker.projects, globalDisabled: globalDisabled)
        }
    }

    /// Sends the change its rules build. Nil means nothing changes, so nothing is sent. A send holds the page until its reply.
    private func send(_ build: () throws -> ServeMutationRequest?) {
        guard !isSaving else {
            return
        }
        do {
            guard let request = try build() else {
                return
            }
            errorMessage = nil
            isSaving = true
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.isSaving = false
                    if case .failure(let error) = result {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
