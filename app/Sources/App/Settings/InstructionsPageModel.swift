import QuestmasterCore
import SwiftUI

/// The Instructions page's state: the row and action the keys are on. The three slots are the general ones, for every project;
/// their states read the runtime snapshot through `actions`. The rules for the stops and the requests are in Core.
@MainActor
final class InstructionsPageModel: ObservableObject {
    @Published private(set) var focus = InstructionsStop.first
    let actions: InstructionsActionsModel

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending) {
        actions = InstructionsActionsModel(runtime: runtime, mutationClient: mutationClient)
        actions.onRemoved = { [weak self] audience in
            // The slot has no file now, so its Clear or Reset is gone: the keys stay on its Edit.
            self?.focus = InstructionsStop(audience: audience)
        }
    }

    var rows: [InstructionsSlotRow] {
        InstructionsSettings.rows(scope: .general, presence: actions.presence(of: .general))
    }

    /// Opening the page puts the keys on the first row's Edit.
    func showFirstStop() {
        focus = .first
    }

    /// j and k: the row up or down.
    func moveStop(by delta: Int) {
        focus = focus.moved(by: delta, presence: actions.presence(of: .general))
    }

    /// h and l: the row's other action, Clear or Reset when the slot has a file.
    func changeValue(by delta: Int) {
        focus = focus.shifted(by: delta, presence: actions.presence(of: .general))
    }

    /// Return: the focused action.
    func activate() {
        perform(focus.resolved(presence: actions.presence(of: .general)))
    }

    /// A click on an action: the keys go to it, and it acts.
    func perform(_ stop: InstructionsStop) {
        focus = stop
        switch stop.action {
        case .edit:
            actions.edit(stop.audience, scope: .general)
        case .clear:
            actions.requestRemove(stop.audience, scope: .general, projectName: nil)
        }
    }
}
