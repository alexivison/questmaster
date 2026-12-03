import AppKit
import QuestmasterCore
import SwiftUI

/// A delete awaiting its answer: the project it would delete, and the confirmation that names it. The sheet presents it as an
/// in-window modal, and each request is its own entry, so a second one is never mistaken for the first.
struct ProjectDeleteConfirmation: Identifiable {
    let id = UUID()
    let projectID: String
    let spec: DestructiveConfirmation
}

/// One project's settings page: its display name and colour, edited in place, and the Memory section's switch and Edit
/// memory action. The page reads its project from the runtime store, so it follows each snapshot. The sheet selects a
/// project with `show`, and `leave` saves what was typed before another page takes the sheet.
///
/// The keys are `SettingsKeys`, applied to the focused stop (`ProjectPageStop`): j and k move between the stops, h and l cycle
/// the colour, and Return acts on the stop. A name is saved when its typing ends (Return, Esc or a click elsewhere); a colour
/// is saved as it is picked.
@MainActor
final class ProjectSettingsModel: ObservableObject {
    /// The project the page shows, by ID.
    @Published private(set) var projectID: String?
    /// The name field's text.
    @Published var nameText = ""
    @Published var color = ColorFieldModel(selected: "")
    @Published var colorFocus = ModalColorFocus()
    /// The focused stop. A page opens on its name, highlighted and not yet typing.
    @Published private(set) var focus = ProjectPageStop.first
    /// The name takes typed text: Return or a click began it, and Return, Esc or a click elsewhere ends it.
    @Published private(set) var isTypingName = false
    @Published var nameNonce = 0
    @Published var errorMessage: String?
    /// True from the switch's send until its reply, so a second press can't send a second change.
    @Published private(set) var isSavingMemory = false
    /// True from the Edit memory send until its reply, so a second press can't open a second editor window.
    @Published private(set) var isOpeningMemory = false
    /// Closes Settings once the memory editor's window is open, so the terminal shows it. The sheet sets it.
    var onMemoryOpened: (() -> Void)?
    /// The Delete row's confirmation, a child modal over the page until it is answered.
    @Published var deleteConfirmation: ProjectDeleteConfirmation?
    /// True from a confirmed delete's send until its reply, so a second Return can't send a second delete.
    @Published private(set) var isDeleting = false
    /// Returns Settings to the Projects list once the project is deleted. The sheet sets it.
    var onDeleted: (() -> Void)?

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

    /// Whether the focused stop takes typed text: the name while it is typed in, or the colour's search.
    var isEditing: Bool {
        isTypingName || color.mode == .search
    }

    /// The Edit memory action's availability for this project and the attached session.
    var memoryEdit: ProjectMemoryEditAvailability {
        ProjectMemoryEdit.availability(
            projectID: projectID,
            attachedSessionID: runtime.avatarAttachedSessionID,
            sessions: runtime.snapshot.tracker.repos.flatMap(\.sessions)
        )
    }

    /// Shows a project's page: its fields start from the project's values, its name is the focused stop, and no text takes the
    /// keys.
    func show(projectID: String) {
        self.projectID = projectID
        let project = self.project
        nameText = project.map { ProjectEditDraft.editing($0).name } ?? ""
        color = ColorFieldModel(selected: project?.color ?? "")
        colorFocus = ModalColorFocus()
        focus = .first
        isTypingName = false
        errorMessage = nil
    }

    /// Leaves the page for another one: a name or a colour still being typed is saved first.
    func leave() {
        leaveEditing()
    }

    /// Leaves the focused text: a name being typed is saved, and a colour search ends on the colour its highlight shows.
    func leaveEditing() {
        leaveNameTyping()
        if color.mode == .search {
            let before = color.mode
            commitColor()
            colorFocus.follow(from: before, to: color.mode)
        }
    }

    /// Ends the name's typing and saves the name. A name that is not being typed is left alone.
    private func leaveNameTyping() {
        guard isTypingName else {
            return
        }
        isTypingName = false
        commitName()
    }

    /// The name field gained or lost the keyboard. A click into it starts typing, and leaving it saves the name.
    func nameFocusChanged(_ editing: Bool) {
        if editing {
            focusByClick(.name)
            isTypingName = true
        } else {
            leaveNameTyping()
        }
    }

    /// A click takes the focus to a stop, as the keys would. The stop being left ends its typing first.
    func focusByClick(_ stop: ProjectPageStop) {
        guard stop != focus else {
            return
        }
        leaveEditing()
        focus = stop
    }

    /// j and k: the next or previous stop. The sheet has already ended any typing a navigation chord would leave.
    func moveStop(by delta: Int) {
        focus = focus.moved(by: delta)
    }

    /// Return on the focused stop: the name enters typing, the colour starts its search, the switch flips, and Edit memory
    /// opens the note.
    func activate() {
        switch focus {
        case .name:
            isTypingName = true
            nameNonce += 1
        case .color:
            let before = color.mode
            color.startSearch(.editCurrent)
            colorFocus.follow(from: before, to: color.mode)
        case .memory:
            toggleMemory()
        case .editMemory:
            editMemory()
        case .delete:
            requestDelete()
        }
    }

    /// The Delete row: asks to delete the page's project, in the standard confirmation that names it. Nothing is sent until
    /// the confirmation is answered.
    func requestDelete() {
        guard let project, !isDeleting, deleteConfirmation == nil else {
            return
        }
        errorMessage = nil
        deleteConfirmation = ProjectDeleteConfirmation(
            projectID: project.id,
            spec: DestructiveConfirmation.deleteProject(name: project.name, projectID: project.id)
        )
    }

    /// The confirmation's answer. Confirmed sends the delete: a refused one shows its reason in the error row and the page
    /// stays, and an accepted one returns Settings to the Projects list.
    func finishDelete(_ confirmation: ProjectDeleteConfirmation, confirmed: Bool) {
        deleteConfirmation = nil
        guard confirmed, !isDeleting else {
            return
        }
        errorMessage = nil
        do {
            let request = try ServeMutationRequests.projectDelete(projectID: confirmation.projectID)
            isDeleting = true
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.isDeleting = false
                    switch result {
                    case .success:
                        self.onDeleted?()
                    case .failure(let error):
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The colour's keys, taken before the page's route: ⌥←/⌥→ in either state, and a search's own keys. A pick or a
    /// cycle saves the colour. True when the colour took the press.
    func handleColorKey(_ press: Keymap.KeyPress) -> Bool {
        guard focus == .color else {
            return false
        }
        let before = color.mode
        let selection = color.selectedIndex
        if let delta = ColorFieldModel.optionCycleDelta(press) {
            color.cycle(delta)
        } else if before == .search, let command = SettingsKeys.searchCommand(press, mode: before, showsSuggestions: color.showsSuggestions) {
            color.apply(command)
        } else {
            return false
        }
        colorFocus.follow(from: before, to: color.mode)
        if color.selectedIndex != selection {
            commitColor()
        }
        return true
    }

    /// h and l, ← and → on the colour: the next or previous colour, saved as it is picked. Nothing on another stop.
    func cycleColor(_ step: Int) {
        guard focus == .color else {
            return
        }
        ModalColorInput.cycle(step, color: &color, colorFocus: &colorFocus)
        commitColor()
    }

    /// A click on the colour's swatch cycled it: the pick saves, as a key's would.
    func colorPickedByClick() {
        commitColor()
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
}
