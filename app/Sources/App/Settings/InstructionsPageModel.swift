import QuestmasterCore
import SwiftUI

/// The Instructions page's state: the row and part the keys are on. The three slots are the general ones, for every project;
/// their text and states are the editor store's (through `actions`), read from the runtime snapshot. The rules for the stops and
/// the requests are in Core.
@MainActor
final class InstructionsPageModel: ObservableObject {
    @Published private(set) var focus = InstructionsStop.first
    let actions: InstructionsActionsModel

    private let scope = InstructionsScope.general

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending, store: InstructionsEditorStore) {
        actions = InstructionsActionsModel(runtime: runtime, mutationClient: mutationClient, store: store)
        actions.onRemoved = { [weak self] audience in
            // The slot has no file now, so its Clear or Reset is gone: the keys stay on its field.
            self?.focus = InstructionsStop(audience: audience)
        }
    }

    var rows: [InstructionsSlotRow] {
        scope.audiences.map { actions.row($0, scope: scope) }
    }

    func parts(of audience: InstructionsAudience) -> [InstructionsPart] {
        actions.parts(of: audience, scope: scope)
    }

    /// The part the keys are on in a row, nil when they are on another row.
    func focusedPart(in audience: InstructionsAudience) -> InstructionsPart? {
        focus.audience == audience ? focus.resolved(parts: parts(of: audience)).part : nil
    }

    /// Opening the page puts the keys on the first row's field, and reads the slots' text.
    func showFirstStop() {
        actions.endTyping()
        focus = .first
        actions.show(scope)
    }

    /// The keys on a row's field, as a landing from outside the page puts them.
    func focusField(of audience: InstructionsAudience) {
        actions.endTyping()
        focus = InstructionsStop(audience: audience)
    }

    /// j and k: the row up or down.
    func moveStop(by delta: Int) {
        actions.endTyping()
        focus = focus.moved(by: delta, audiences: scope.audiences, parts: parts(of:))
    }

    /// h and l: the row's field or one of its buttons.
    func changeValue(by delta: Int) {
        focus = focus.shifted(by: delta, parts: parts(of: focus.audience))
    }

    /// Return: the focused part.
    func activate() {
        perform(focus.resolved(parts: parts(of: focus.audience)))
    }

    /// A click on a part: the keys go to it, and it acts.
    func perform(_ stop: InstructionsStop) {
        focus = stop
        actions.perform(stop.part, audience: stop.audience, scope: scope, projectName: nil)
    }

    /// ⌘S: saves the focused row.
    func saveFocused() {
        actions.save(focus.audience, scope: scope)
    }

    /// The text field of a row gained or lost the keyboard: a click into it puts the keys on it.
    func fieldFocusChanged(_ audience: InstructionsAudience, editing: Bool) {
        if editing {
            focus = InstructionsStop(audience: audience)
        }
        actions.fieldFocusChanged(audience, editing: editing)
    }
}
