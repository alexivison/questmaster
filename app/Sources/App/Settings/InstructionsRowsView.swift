import AppKit
import QuestmasterCore
import SwiftUI

/// The text field's measure: how tall the laid-out text is, for the field to grow with it (`InstructionsFieldHeight`).
enum InstructionsSlotMetrics {
    /// The field's text width in a column `columnWidth` wide: the column, less the slot's inset, the border and the text's inset on
    /// each side.
    static func textWidth(columnWidth: CGFloat) -> CGFloat {
        columnWidth - 2 * (SettingsMetrics.contentInset + FormTextAreaMetrics.inset.width + Token.Size.divider)
    }

    static func contentHeight(of text: String, columnWidth: CGFloat) -> CGFloat {
        let textWidth = textWidth(columnWidth: columnWidth)
        let font = FormTextAreaMetrics.font
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        // A trailing line break opens a line the measure leaves out.
        let trailing = text.hasSuffix("\n") ? lineHeight : 0
        return measured.height.rounded(.up) + trailing + 2 * FormTextAreaMetrics.inset.height
    }
}

/// One instructions slot, for the General page and a project's page alike: its name and state chip, its text in an editable
/// field that grows with it, then a line of the byte counter and the actions that apply. A conflict adds a bar of its two choices
/// over that line, and a refusal a red line under the field. The part the keys are on takes the cursor. The page owns the keys,
/// the requests and the confirmation; the slot renders and reports a click or a change of text.
struct InstructionsSlotView: View {
    @Environment(\.settingsColumnWidth) private var columnWidth
    let row: InstructionsSlotRow
    let editor: InstructionsEditorState
    /// The slot's parts now, in order: the field, then the buttons that apply.
    let parts: [InstructionsPart]
    /// The part the keys are on in this slot, nil when they are on another.
    let focusedPart: InstructionsPart?
    /// A change focuses the text field.
    let focusNonce: Int
    let isBusy: Bool
    /// A project's page has the slot's name and chip in its group label instead.
    var showsHeader = true
    let onPart: (InstructionsPart) -> Void
    let onText: (String) -> Void
    let onFieldFocus: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                header
                    .padding(.bottom, Space.item)
            }
            field
            if editor.isConflicted {
                conflictBar
                    .padding(.top, Space.item)
            }
            if let message {
                Text(message)
                    .font(AppFonts.settingsDetail.swiftUI)
                    .foregroundStyle(AppPalette.deleted.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Space.row)
            }
            actions
                .padding(.top, Space.item)
        }
        .settingsContentInset()
        .padding(.top, showsHeader ? SettingsMetrics.rowPadding : Space.row)
        .padding(.bottom, SettingsMetrics.rowPadding)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.item) {
            Text(row.title)
                .font(AppFonts.settingsText.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .frame(maxWidth: .infinity, alignment: .leading)
            SettingsStateChip(chip: InstructionsSlotChip(row: row, editor: editor))
        }
    }

    private var field: some View {
        FormTextArea(
            text: Binding(get: { editor.text }, set: onText),
            placeholder: editor.isLoaded ? "No instructions." : "Loading…",
            focusNonce: focusNonce,
            focused: focusedPart == .field,
            isEditable: editor.isLoaded && !editor.isSaving,
            invalid: editor.isOverLimit || editor.validationError != nil,
            onFocusChanged: onFieldFocus
        )
        .frame(height: InstructionsFieldHeight.height(contentHeight: InstructionsSlotMetrics.contentHeight(of: editor.text, columnWidth: columnWidth)))
        .accessibilityLabel("\(row.title) instructions")
    }

    /// Why the unsaved text can't be saved, or a failure, in the deleted red under the field.
    private var message: String? {
        editor.validationError ?? editor.error
    }

    private var conflictBar: some View {
        HStack(spacing: Space.item) {
            Text("!")
                .foregroundStyle(AppPalette.gitRed.swiftUI)
            Text("The file changed while you were editing.")
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .frame(maxWidth: .infinity, alignment: .leading)
            button("Load file", .loadFile)
            button("Overwrite", .overwrite)
        }
        .font(AppFonts.settingsDetail.swiftUI)
        .padding(.vertical, Space.row)
        .padding(.leading, Space.item)
        .padding(.trailing, Space.row)
        .background(RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius).fill(AppPalette.item.swiftUI))
        .overlay(RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius).strokeBorder(AppPalette.line.swiftUI, lineWidth: Token.Size.divider))
    }

    private var actions: some View {
        HStack(alignment: .center, spacing: Space.item) {
            Text(editor.counterText)
                .font(AppFonts.settingsDetail.swiftUI)
                .foregroundStyle((editor.isOverLimit ? AppPalette.deleted : AppPalette.textMeta).swiftUI)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !editor.isConflicted, editor.isDirty {
                button("Revert", .revert)
                saveButton
            }
            if row.hasFile {
                button(row.removeLabel, .remove)
            }
            Button("Open in editor") { onPart(.openEditor) }
                .buttonStyle(SettingsLinkButtonStyle(glyph: .discShellTerminal))
                .disabled(!parts.contains(.openEditor) || isBusy)
                .settingsControlCursor(focusedPart == .openEditor)
        }
        .frame(minHeight: ControlHeight.compact)
    }

    private var saveButton: some View {
        Button("Save") { onPart(.save) }
            .buttonStyle(GoldButtonStyle(compact: true))
            .disabled(!parts.contains(.save) || isBusy)
            .settingsControlCursor(focusedPart == .save)
    }

    private func button(_ title: String, _ part: InstructionsPart) -> some View {
        Button(title) { onPart(part) }
            .buttonStyle(OutlineButtonStyle(compact: true))
            .disabled(!parts.contains(part) || isBusy)
            .settingsControlCursor(focusedPart == part)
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
