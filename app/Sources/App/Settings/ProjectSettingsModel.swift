import AppKit
import QuestmasterCore
import SwiftUI

/// One project's settings page: its display name and colour, edited in place, and the Memory section's switch and Edit
/// memory action. The page reads its project from the runtime store, so it follows each snapshot. The sheet selects a
/// project with `show`, and `leave` saves what was typed before another page takes the sheet.
@MainActor
final class ProjectSettingsModel: ObservableObject {
    /// The focus stops, top to bottom: the order Tab moves through them.
    enum Field: CaseIterable {
        case name
        case color
        case memory
        case editMemory
    }

    /// The project the page shows, by ID.
    @Published private(set) var projectID: String?
    /// The name field's text. A change is saved on Return, or when focus leaves the field.
    @Published var nameText = ""
    @Published var color = ColorFieldModel(selected: "")
    @Published var colorFocus = ModalColorFocus()
    /// The focused stop, or nil while none has the keys: then K and J step through the sidebar, and Tab takes the first stop.
    @Published private(set) var focus: Field?
    @Published var nameNonce = 0
    @Published var errorMessage: String?
    /// True from the switch's send until its reply, so a second press can't send a second change.
    @Published private(set) var isSavingMemory = false
    /// True from the Edit memory send until its reply, so a second press can't open a second editor window.
    @Published private(set) var isOpeningMemory = false
    /// Closes Settings once the memory editor's window is open, so the terminal shows it. The sheet sets it.
    var onMemoryOpened: (() -> Void)?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        self.runtime = runtime
        self.mutationClient = mutationClient
    }

    /// The page's project as the snapshot lists it: nil once it is no longer listed.
    var project: TrackerProject? {
        guard let projectID else {
            return nil
        }
        return runtime.snapshot.tracker.projects.first { $0.id == projectID }
    }

    /// Whether the keys are typing: the name's text, or a colour search's letters. Section keys wait for them.
    var isTyping: Bool {
        focus == .name || (focus == .color && color.mode == .search)
    }

    var keyContext: ModalKeyContext {
        ModalKeyContext(focus: keyFocus, fieldCount: Field.allCases.count, hasTextFields: true, submitting: false, submits: true)
    }

    /// The Edit memory action's availability for this project and the attached session.
    var memoryEdit: ProjectMemoryEditAvailability {
        ProjectMemoryEdit.availability(
            projectID: projectID,
            attachedSessionID: runtime.avatarAttachedSessionID,
            sessions: runtime.snapshot.tracker.repos.flatMap(\.sessions)
        )
    }

    /// Shows a project's page: its fields start from the project's values, and no stop holds the keys.
    func show(projectID: String) {
        self.projectID = projectID
        let project = self.project
        nameText = project.map { ProjectEditDraft.editing($0).name } ?? ""
        color = ColorFieldModel(selected: project?.color ?? "")
        colorFocus = ModalColorFocus()
        focus = nil
        errorMessage = nil
    }

    /// Leaves the page for another one: a name or colour still to save is saved first.
    func leave() {
        commitName()
        commitColor()
    }

    /// Tab, ⇧Tab, ⌃J and ⌃K: the next stop, wrapping.
    func moveFocus(by delta: Int) {
        let stops = Field.allCases
        let current = focus.flatMap { stops.firstIndex(of: $0) } ?? (delta > 0 ? -1 : stops.count)
        moveFocus(to: stops[(current + delta + stops.count) % stops.count])
    }

    /// A stop taken directly, by a click or by the keys. The stop being left saves its change first.
    func moveFocus(to field: Field, byClick: Bool = false) {
        guard field != focus else {
            return
        }
        saveFocusedChange()
        focus = field
        guard !byClick else {
            return
        }
        switch field {
        case .name:
            nameNonce += 1
        case .color:
            colorFocus.sinkNonce += 1
        case .memory, .editMemory:
            break
        }
    }

    /// Return: the focused stop's action. A name or colour saves, the switch flips, and Edit memory opens the note.
    func submit() {
        switch focus {
        case .name?:
            commitName()
        case .color?:
            commitColor()
        case .memory?:
            toggleMemory()
        case .editMemory?:
            editMemory()
        case nil:
            break
        }
    }

    /// The focused stop's own keys, taken before the shared modal keys: the colour input's, and Space on the switch. The name
    /// takes its own keys, and Edit memory takes only Return.
    func handleFieldKey(_ event: NSEvent) -> Bool {
        switch focus {
        case .name?, .editMemory?, nil:
            return false
        case .color?:
            return ModalColorInput.handle(event, color: &color, colorFocus: &colorFocus)
        case .memory?:
            let press = event.keymapPress
            guard press.keyCode == 49, press.modifiers.isEmpty else {
                return false
            }
            toggleMemory()
            return true
        }
    }

    /// ← and → on the colour select, cycling it as the Add Project sheet does.
    func cycleColor(_ step: Int) {
        guard focus == .color else {
            return
        }
        ModalColorInput.cycle(step, color: &color, colorFocus: &colorFocus)
    }

    /// The Enable Memory switch: the project's opposite state, sent until its reply.
    func toggleMemory() {
        guard let project, !isSavingMemory else {
            return
        }
        do {
            let request = try MemorySettings.projectSwitchRequest(project: project)
            errorMessage = nil
            isSavingMemory = true
            send(request) { [weak self] in
                self?.isSavingMemory = false
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Opens the project's memory note in the attached session's terminal, then closes Settings so the editor's window
    /// shows. A failure shows in the sheet's error row.
    func editMemory() {
        guard case .available(let target) = memoryEdit, !isOpeningMemory else {
            return
        }
        errorMessage = nil
        do {
            let request = try ServeMutationRequests.projectMemoryEdit(projectID: target.projectID, sessionID: target.sessionID)
            isOpeningMemory = true
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.isOpeningMemory = false
                    switch result {
                    case .success:
                        self.onMemoryOpened?()
                    case .failure(let error):
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The change the focused stop holds, saved as the stop is left: a name's text, or the colour the swatch shows.
    private func saveFocusedChange() {
        switch focus {
        case .name?:
            commitName()
        case .color?:
            commitColor()
        case .memory?, .editMemory?, nil:
            break
        }
    }

    /// Saves the name field's text as the project's name. An empty name clears the override, back to the folder's name.
    private func commitName() {
        guard let project else {
            return
        }
        var draft = ProjectEditDraft.editing(project)
        draft.name = nameText
        save(draft)
    }

    /// Saves the colour the swatch shows. A colour left as it was keeps the project's own value, so one the palette doesn't
    /// list isn't taken for none.
    private func commitColor() {
        guard let project else {
            return
        }
        var committed = color
        committed.commitPendingPick()
        committed.endSearch()
        color = committed
        let isUnchanged = committed.selectedIndex == ColorFieldModel(selected: project.color).selectedIndex
        var draft = ProjectEditDraft.editing(project)
        draft.color = isUnchanged ? draft.initialColor : committed.selectedColor
        save(draft)
    }

    /// Sends a draft's change, when it made one.
    private func save(_ draft: ProjectEditDraft) {
        do {
            guard let request = try draft.saveRequest() else {
                return
            }
            errorMessage = nil
            send(request)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Sends a change. A failed reply shows in the error row; `onReply` runs after either reply.
    private func send(_ request: ServeMutationRequest, onReply: @escaping () -> Void = {}) {
        mutationClient.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                if case .failure(let error) = result {
                    self.errorMessage = error.localizedDescription
                }
                onReply()
            }
        }
    }

    /// The modal key context of the focused stop: a name's text takes the line keys, a colour's select cycles, and the
    /// switch and the action have none.
    private var keyFocus: ModalKeyContext.Focus? {
        switch focus {
        case .name?:
            return .line
        case .color?:
            return color.mode == .select ? .select : .line
        case .memory?, .editMemory?, nil:
            return nil
        }
    }
}
