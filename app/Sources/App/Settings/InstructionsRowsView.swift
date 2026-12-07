import QuestmasterCore
import SwiftUI

/// The layout of an instructions row's controls: the state word, then Edit, then Clear or Reset. Clear's place stays reserved
/// while the slot has no file, so Edit stays where it is.
enum InstructionsRowMetrics {
    static let stateWidth: CGFloat = 80
    static let buttonWidth: CGFloat = 100
}

/// One slot's row, for the General page and a project's page alike: its audience and what it is added to, its state, and its
/// actions. The action the keys are on takes the highlight. The page owns the keys, the requests and the confirmation; the row
/// renders and reports a click.
struct InstructionsRowView: View {
    let row: InstructionsSlotRow
    /// The action the keys are on in this row, nil when they are on another row.
    let focusedAction: InstructionsAction?
    let canEdit: Bool
    let isBusy: Bool
    let onAction: (InstructionsAction) -> Void

    var body: some View {
        SettingsPageRow(title: row.title, description: row.description) {
            HStack(spacing: Space.item) {
                Text(row.stateLabel)
                    .font(Font(AppFonts.settingsDetail))
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .frame(width: InstructionsRowMetrics.stateWidth, alignment: .leading)
                Button("Edit") { onAction(.edit) }
                    .buttonStyle(OutlineButtonStyle(width: InstructionsRowMetrics.buttonWidth))
                    .disabled(!canEdit || isBusy)
                    .settingsRowHighlight(focusedAction == .edit ? .highlighted : .rest)
                if row.hasFile {
                    Button(row.removeLabel) { onAction(.clear) }
                        .buttonStyle(OutlineButtonStyle(width: InstructionsRowMetrics.buttonWidth))
                        .disabled(isBusy)
                        .settingsRowHighlight(focusedAction == .clear ? .highlighted : .rest)
                } else {
                    Color.clear.frame(width: InstructionsRowMetrics.buttonWidth, height: ControlHeight.control)
                }
            }
        }
    }
}

/// The confirmation a Clear or Reset opens, over its page.
extension View {
    func instructionsRemoveConfirmation(_ actions: InstructionsActionsModel) -> some View {
        inWindowSheet(item: Binding(get: { actions.confirmation }, set: { actions.confirmation = $0 })) { request in
            DestructiveConfirmationSheetView(spec: request.spec) { confirmed in
                actions.finishRemove(request, confirmed: confirmed)
            }
        }
    }
}
