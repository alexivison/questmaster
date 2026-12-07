import QuestmasterCore
import SwiftUI

/// Settings > one project. The Projects list opens it, and the sidebar lists it under Projects. Its breadcrumb goes back to the
/// list. It edits the project's display name and colour in place, holds the project's one instructions slot, and ends with the
/// Delete row. A name saves when its typing ends, and a colour saves as it is picked; the slot's text saves with its Save button
/// or ⌘S.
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
        .environment(\.formFieldHeight, SettingsMetrics.fieldHeight)
        .floatingDropdownHost()
        .inWindowSheet(item: $model.deleteConfirmation) { request in
            DestructiveConfirmationSheetView(spec: request.spec) { confirmed in
                model.finishDelete(request, confirmed: confirmed)
            }
        }
        .instructionsRemoveConfirmation(model.instructions)
    }

    private var page: some View {
        SettingsPage(scrollID: scrollID) {
            header
            SettingsGroup(title: "General") {
                nameRow
                colorRow
            }
            instructionsGroup
            deleteRow
        }
    }

    /// The stop the keys are on, as the id of the piece to bring into view.
    private var scrollID: String {
        switch model.focus {
        case .name: return "name"
        case .color: return "color"
        case .instructions: return "instructions"
        case .delete: return "delete"
        }
    }

    /// The back arrow, then "Projects / <name>" with the name in the project's colour, and the folder under it.
    private var header: some View {
        let project = model.project
        return SettingsPageHeader(
            subtitle: ProjectPathDisplay.shortened(project?.path ?? "", homeDirectory: NSHomeDirectory()),
            leading: {
                ChromeIconButton(glyph: .icon(.dockBackArrow), accessibilityLabel: "Back to Projects", tooltip: "Back (Esc)", action: onBack)
            },
            title: {
                // The link and the separator are one run of text, so the separator sits against the link.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Button(action: onBack) {
                        Text(ProjectPageTitle.backLabel)
                            .fontWeight(.regular)
                            .foregroundStyle(AppPalette.textMeta.swiftUI)
                    }
                    .buttonStyle(.plain)
                    Text(ProjectPageTitle.separator)
                        .fontWeight(.regular)
                        .foregroundStyle(AppPalette.line.swiftUI)
                    Text(project?.name ?? "")
                        .foregroundStyle(AppPalette.projectLabel(project?.color ?? "", fallback: AppPalette.text).swiftUI)
                        .truncationMode(.tail)
                }
            },
            trailing: { EmptyView() }
        )
    }

    private var nameRow: some View {
        SettingsRow(
            title: "Display name",
            description: "Empty uses the folder's name.",
            cursor: model.focus == .name
        ) {
            FormTextField(
                text: $model.nameText,
                placeholder: model.project?.defaultName ?? "Project name",
                focusNonce: model.nameNonce,
                focused: model.focus == .name,
                onFocusChanged: model.nameFocusChanged
            )
            .accessibilityLabel("Display name")
            .frame(width: SettingsMetrics.fieldWidth)
        }
        .id("name")
    }

    private var colorRow: some View {
        SettingsRow(
            title: "Colour",
            description: "The project's colour in the tracker.",
            divided: true,
            cursor: model.focus == .color
        ) {
            ModalColorInput(
                color: $model.color,
                colorFocus: $model.colorFocus,
                focused: model.focus == .color,
                onFocus: { model.focusByClick(.color) },
                onChange: model.colorPickedByClick
            )
            .frame(width: SettingsMetrics.fieldWidth)
        }
        .background(FocusSink(nonce: model.colorFocus.sinkNonce))
        .id("color")
    }

    /// The project's one slot, for both roles. Open in editor stays disabled, with the reason under the slot, until a Questmaster
    /// session is attached.
    private var instructionsGroup: some View {
        let actions = model.instructions
        let availability = actions.editAvailability(of: model.instructionsScope)
        let row = model.instructionsRow
        let editor = actions.state(of: row.audience, scope: model.instructionsScope)
        return SettingsGroup(
            title: "Shared instructions",
            note: "This project's masters and workers, after the general ones",
            accessory: { SettingsStateChip(chip: InstructionsSlotChip(row: row, editor: editor)) },
            content: {
                InstructionsSlotView(
                    row: row,
                    editor: editor,
                    parts: model.instructionsParts(of: row.audience),
                    focusedPart: model.focusedInstructionsPart,
                    focusNonce: actions.focusNonces[row.audience] ?? 0,
                    isBusy: actions.isBusy,
                    showsHeader: false,
                    onPart: { model.performInstructions(InstructionsStop(audience: row.audience, part: $0)) },
                    onText: { actions.setText($0, audience: row.audience, scope: model.instructionsScope) },
                    onFieldFocus: { model.instructionsFieldFocusChanged(editing: $0) }
                )
                SettingsFootnote(text: InstructionsSettings.caption(scope: model.instructionsScope, edit: availability))
            }
        )
        .id("instructions")
    }

    /// The page's last row: the project's removal, with its one line and a red Delete. Return on the stop, or the button,
    /// asks first, and the confirmation names the project.
    private var deleteRow: some View {
        SettingsRow(
            title: "Delete project",
            description: "Hides it from Projects and the tracker. Sessions, quests and instructions are kept.",
            cursor: model.focus == .delete
        ) {
            Button("Delete", action: model.requestDelete)
                .buttonStyle(DangerButtonStyle(compact: true))
                .disabled(model.isDeleting)
        }
        .id("delete")
    }
}
