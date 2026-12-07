import AppKit
import Combine
import QuestmasterCore
import SwiftUI

/// A delete awaiting its answer: the project it would delete, and the confirmation that names it. The sheet presents it as an
/// in-window modal, and each request is its own entry, so a second one is never mistaken for the first.
struct ProjectDeleteConfirmation: Identifiable {
    let id = UUID()
    let projectID: String
    let spec: DestructiveConfirmation
}

/// One project's settings page: its display name and colour, edited in place, and its Instructions rows. The page reads its project from the runtime store, so it follows each snapshot. The sheet selects a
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
    /// The Instructions rows' actions: Edit opens a slot's editor, Clear removes its file.
    let instructions: InstructionsActionsModel
    /// The Delete row's confirmation, a child modal over the page until it is answered.
    @Published var deleteConfirmation: ProjectDeleteConfirmation?
    /// True from a confirmed delete's send until its reply, so a second Return can't send a second delete.
    @Published private(set) var isDeleting = false
    /// Returns Settings to the Projects list once the project is deleted. The sheet sets it.
    var onDeleted: (() -> Void)?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending
    private var instructionsChanges: AnyCancellable?

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending, instructionsStore: InstructionsEditorStore) {
        self.runtime = runtime
        self.mutationClient = mutationClient
        instructions = InstructionsActionsModel(runtime: runtime, mutationClient: mutationClient, store: instructionsStore)
        instructionsChanges = instructions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        instructions.onRemoved = { [weak self] audience in
            // The slot has no file now, so its Clear is gone: the keys stay on its field.
            self?.focus = .instructions(InstructionsStop(audience: audience))
        }
    }

    /// The page's instructions scope: its project's slots.
    var instructionsScope: InstructionsScope {
        .project(projectID ?? "")
    }

    /// The project's slots that have a file.
    var instructionsPresence: InstructionsPresence {
        project?.instructions ?? .none
    }

    /// The project's one row, for the shared audience, as the page draws it.
    var instructionsRow: InstructionsSlotRow {
        instructions.row(.shared, scope: instructionsScope)
    }

    func instructionsParts(of audience: InstructionsAudience) -> [InstructionsPart] {
        instructions.parts(of: audience, scope: instructionsScope)
    }

    /// The instructions part the keys are on, nil when they are on another stop.
    var focusedInstructionsPart: InstructionsPart? {
        guard case .instructions(let stop) = focus else {
            return nil
        }
        return stop.resolved(parts: instructionsParts(of: stop.audience)).part
    }

    /// An instructions part: the keys go to it, and it acts.
    func performInstructions(_ stop: InstructionsStop) {
        focusByClick(.instructions(stop))
        act(on: stop)
    }

    private func act(on stop: InstructionsStop) {
        instructions.perform(stop.part, audience: stop.audience, scope: instructionsScope, projectName: project?.name)
    }

    /// ⌘S: saves the project's slot.
    func saveInstructions() {
        instructions.save(.shared, scope: instructionsScope)
    }

    /// The text field gained or lost the keyboard: a click into it puts the keys on it.
    func instructionsFieldFocusChanged(editing: Bool) {
        if editing {
            focusByClick(.instructions(InstructionsStop(audience: .shared)))
        }
        instructions.fieldFocusChanged(.shared, editing: editing)
    }

    /// The page's project as the snapshot lists it: nil once it is no longer listed.
    var project: TrackerProject? {
        guard let projectID else {
            return nil
        }
        return runtime.snapshot.tracker.projects.first { $0.id == projectID }
    }

    /// Whether the focused stop takes typed text: the name while it is typed in, the colour's search, or the instructions text.
    var isEditing: Bool {
        isTypingName || color.mode == .search || instructions.typing != nil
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
        instructions.endTyping()
        instructions.show(instructionsScope)
    }

    /// Leaves the page for another one: a name or a colour still being typed is saved first.
    func leave() {
        leaveEditing()
    }

    /// Leaves the focused text: a name being typed is saved, and a colour search ends on the colour its highlight shows.
    func leaveEditing() {
        leaveNameTyping()
        instructions.endTyping()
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
        focus = focus.moved(by: delta, parts: instructionsParts(of:))
    }

    /// Return on the focused stop: the name enters typing, the colour starts its search, an Instructions row runs its Edit or
    /// Clear, and Delete asks first.
    func activate() {
        switch focus {
        case .name:
            isTypingName = true
            nameNonce += 1
        case .color:
            let before = color.mode
            color.startSearch(.editCurrent)
            colorFocus.follow(from: before, to: color.mode)
        case .instructions(let stop):
            act(on: stop.resolved(parts: instructionsParts(of: stop.audience)))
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

    /// h and l on the Instructions row: its field or one of its buttons. Nothing on another stop.
    func shiftInstructionsPart(_ step: Int) {
        guard case .instructions(let stop) = focus else {
            return
        }
        focus = .instructions(stop.shifted(by: step, parts: instructionsParts(of: stop.audience)))
    }

    /// A click on the colour's swatch cycled it: the pick saves, as a key's would.
    func colorPickedByClick() {
        commitColor()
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
