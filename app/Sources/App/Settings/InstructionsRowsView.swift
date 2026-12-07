import QuestmasterCore
import SwiftUI

/// The layout of an instructions row: its text field, and the controls under it.
enum InstructionsRowMetrics {
    /// Room for about eight lines of 12pt text; longer text scrolls inside the field.
    static let fieldHeight: CGFloat = 160
    static let buttonWidth: CGFloat = 100
    /// A conflict's two choices are longer words than the other buttons'.
    static let choiceWidth: CGFloat = 120
    static let pressedOpacity = 0.8
}

/// "Open in editor": the row's secondary action, a text button one step under the main buttons' height.
private struct InstructionsLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppFonts.settingsDetail.swiftUI)
            .foregroundStyle(AppPalette.textMeta.swiftUI)
            .padding(.horizontal, Space.item)
            .frame(height: ControlHeight.compact)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? InstructionsRowMetrics.pressedOpacity : 1)
    }
}

/// One slot's row, for the General page and a project's page alike: its name, what it is added to and its state, then the text in
/// an editable field, then the byte counter and the actions. The part the keys are on takes the highlight. The page owns the keys,
/// the requests and the confirmation; the row renders and reports a click or a change of text.
struct InstructionsRowView: View {
    let row: InstructionsSlotRow
    let editor: InstructionsEditorState
    /// The row's parts now, in order: the field, then the buttons that apply.
    let parts: [InstructionsPart]
    /// The part the keys are on in this row, nil when they are on another row.
    let focusedPart: InstructionsPart?
    /// A change focuses the text field.
    let focusNonce: Int
    let isBusy: Bool
    let onPart: (InstructionsPart) -> Void
    let onText: (String) -> Void
    let onFieldFocus: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            header
            field
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.row) {
                Text(row.title)
                    .font(Font(AppFonts.settingsText))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                Text(row.description)
                    .font(Font(AppFonts.settingsDetail))
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(statusText)
                .font(Font(AppFonts.settingsDetail))
                .foregroundStyle(AppPalette.textMeta.swiftUI)
        }
    }

    /// The slot's state and what is pending on its text: "custom · unsaved".
    private var statusText: String {
        [row.stateLabel, editor.pendingLabel].compactMap { $0 }.joined(separator: " · ")
    }

    private var field: some View {
        FormTextArea(
            text: Binding(get: { editor.text }, set: onText),
            placeholder: editor.isLoaded ? "No instructions." : "Loading…",
            focusNonce: focusNonce,
            focused: focusedPart == .field,
            isEditable: editor.isLoaded && !editor.isSaving,
            onFocusChanged: onFieldFocus
        )
        .frame(height: InstructionsRowMetrics.fieldHeight)
        .accessibilityLabel("\(row.title) instructions")
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: Space.item) {
            notes
            if editor.isConflicted {
                button("Load file", .loadFile, width: InstructionsRowMetrics.choiceWidth)
                button("Overwrite", .overwrite, width: InstructionsRowMetrics.choiceWidth)
            } else if editor.isDirty {
                button("Revert", .revert, width: InstructionsRowMetrics.buttonWidth)
                saveButton
            }
            if row.hasFile {
                button(row.removeLabel, .remove, width: InstructionsRowMetrics.buttonWidth)
            }
            Button("Open in editor") { onPart(.openEditor) }
                .buttonStyle(InstructionsLinkButtonStyle())
                .disabled(!parts.contains(.openEditor) || isBusy)
                .settingsRowHighlight(focusedPart == .openEditor ? .highlighted : .rest)
        }
    }

    /// The byte counter, then whatever needs saying about the text: why it can't be saved, that the file changed, or a failure.
    private var notes: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.item) {
            Text(editor.counterText)
                .foregroundStyle(counterColor)
            if let message {
                Text(message)
                    .foregroundStyle(AppPalette.deleted.swiftUI)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Font(AppFonts.settingsDetail))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var counterColor: Color {
        (editor.isOverLimit ? AppPalette.deleted : AppPalette.textMeta).swiftUI
    }

    private var message: String? {
        if editor.isConflicted {
            return "The file changed on disk. Load its text, or save yours over it."
        }
        return editor.validationError ?? editor.error
    }

    private var saveButton: some View {
        Button("Save") { onPart(.save) }
            .buttonStyle(GoldButtonStyle(width: InstructionsRowMetrics.buttonWidth))
            .disabled(!parts.contains(.save) || isBusy)
            .settingsRowHighlight(focusedPart == .save ? .highlighted : .rest)
    }

    private func button(_ title: String, _ part: InstructionsPart, width: CGFloat) -> some View {
        Button(title) { onPart(part) }
            .buttonStyle(OutlineButtonStyle(width: width))
            .disabled(!parts.contains(part) || isBusy)
            .settingsRowHighlight(focusedPart == part ? .highlighted : .rest)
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
