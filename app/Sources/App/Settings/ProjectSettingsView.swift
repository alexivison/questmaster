import QuestmasterCore
import SwiftUI

/// The Project settings page's layout: the display name and colour, edited in place, then the project's one instructions slot. A
/// name saves when its typing ends, and a colour saves as it is picked; the slot's text saves with its Save button or ⌘S.
enum ProjectSettingsMetrics {
    static let editButtonWidth: CGFloat = 160
    /// From the name and colour rows to the Instructions section, and from the Instructions section to the Delete row: a group of blocks apart.
    static let blockGap = Space.group
}

/// Settings > one project. The Projects list opens it, and the sidebar lists it under Projects. Its breadcrumb goes back to the
/// list. It edits the project's display name and colour in place, holds the project's instructions slot, and ends with the Delete row.
struct ProjectSettingsView: View {
    @ObservedObject var model: ProjectSettingsModel
    /// Goes back to the Projects list: the breadcrumb's arrow and its "Projects" link.
    let onBack: () -> Void

    var body: some View {
        Group {
            if model.project != nil {
                page
            } else {
                EmptyState()
                    .frame(width: SettingsMetrics.columnWidth, height: SettingsProjectsMetrics.emptyHeight)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .floatingDropdownHost()
        .inWindowSheet(item: $model.deleteConfirmation) { request in
            DestructiveConfirmationSheetView(spec: request.spec) { confirmed in
                model.finishDelete(request, confirmed: confirmed)
            }
        }
        .instructionsRemoveConfirmation(model.instructions)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: ProjectSettingsMetrics.blockGap) {
            VStack(alignment: .leading, spacing: Space.section) {
                ProjectPageHeading(title: ProjectPageTitle(projectName: model.project?.name ?? ""), onBack: onBack)
                nameRow
                colorRow
            }
            instructionsSlot
            deleteRow
        }
    }

    private var nameRow: some View {
        SettingsPageRow(
            title: "Display name",
            description: "Shown in the tracker. Clear it to use the folder's name."
        ) {
            FormTextField(
                text: $model.nameText,
                placeholder: model.project?.defaultName ?? "Project name",
                focusNonce: model.nameNonce,
                focused: model.focus == .name,
                onFocusChanged: model.nameFocusChanged
            )
            .accessibilityLabel("Display name")
            .frame(width: SettingsMetrics.fieldWidth, height: ControlHeight.field)
        }
    }

    private var colorRow: some View {
        SettingsPageRow(
            title: "Color",
            description: "The color shown for this project in the tracker."
        ) {
            ModalColorInput(
                color: $model.color,
                colorFocus: $model.colorFocus,
                focused: model.focus == .color,
                onFocus: { model.focusByClick(.color) },
                onChange: model.colorPickedByClick
            )
            .frame(width: SettingsMetrics.fieldWidth, height: ControlHeight.field)
        }
        .background(FocusSink(nonce: model.colorFocus.sinkNonce))
    }

    /// The project's one slot, for both roles. Open in editor stays disabled, with the reason under the row, until a Questmaster
    /// session is attached.
    private var instructionsSlot: some View {
        let actions = model.instructions
        let availability = actions.editAvailability(of: model.instructionsScope)
        let row = model.instructionsRow
        return VStack(alignment: .leading, spacing: Space.item) {
            InstructionsRowView(
                row: row,
                editor: actions.state(of: row.audience, scope: model.instructionsScope),
                parts: model.instructionsParts(of: row.audience),
                focusedPart: model.focusedInstructionsPart,
                focusNonce: actions.focusNonces[row.audience] ?? 0,
                isBusy: actions.isBusy,
                onPart: { model.performInstructions(InstructionsStop(audience: row.audience, part: $0)) },
                onText: { actions.setText($0, audience: row.audience, scope: model.instructionsScope) },
                onFieldFocus: { model.instructionsFieldFocusChanged(editing: $0) }
            )
            Text(InstructionsSettings.caption(scope: model.instructionsScope, edit: availability))
                .font(Font(AppFonts.settingsDetail))
                .foregroundStyle(AppPalette.textMeta.swiftUI)
        }
    }

    /// The page's last row: the project's removal, with its one line and a red Delete. Return on the stop, or the button,
    /// asks first, and the confirmation names the project.
    private var deleteRow: some View {
        SettingsPageRow(
            title: "Delete project",
            description: "Removes this project from the Projects list and the tracker. Its sessions, quests and instructions are kept."
        ) {
            Button("Delete", action: model.requestDelete)
                .buttonStyle(DangerButtonStyle(width: ProjectSettingsMetrics.editButtonWidth))
                .disabled(model.isDeleting)
        }
        .settingsRowHighlight(model.focus == .delete ? .highlighted : .rest)
    }
}

/// The page's breadcrumb over the rule: a back arrow, then "Projects - <name>". The arrow and "Projects" both go back
/// to the Projects list, with a click as the keys' Esc does. The title is the page title, 14pt regular.
private struct ProjectPageHeading: View {
    let title: ProjectPageTitle
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            HStack(alignment: .center, spacing: Space.item) {
                ChromeIconButton(glyph: .icon(.dockBackArrow), accessibilityLabel: "Back to Projects", tooltip: "Back (Esc)", action: onBack)
                // The link and the separator are one run of text, so the separator sits against the link.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Button(action: onBack) {
                        Text(ProjectPageTitle.backLabel)
                    }
                    .buttonStyle(.plain)
                    Text(ProjectPageTitle.separator + title.projectName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(Font(AppFonts.settingsPageTitle))
                .foregroundStyle(AppPalette.textBody.swiftUI)
            }
            SettingsRule()
        }
    }
}
