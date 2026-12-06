import QuestmasterCore
import SwiftUI

/// The Project settings page's layout: the display name and colour, edited in place, then the Instructions section. A name saves
/// when its typing ends, and a colour saves as it is picked; the Edit instructions action sits under them.
enum ProjectSettingsMetrics {
    static let editButtonWidth: CGFloat = 160
    /// From the name and colour rows to the Instructions section, and from the Instructions section to the Delete row: a group of blocks apart.
    static let blockGap = Space.group
}

/// Settings > one project. The Projects list opens it, and the sidebar lists it under Projects. Its breadcrumb goes back to the
/// list. It edits the project's display name and colour in place, holds the Instructions section, and ends with the Delete row.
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
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: ProjectSettingsMetrics.blockGap) {
            VStack(alignment: .leading, spacing: Space.section) {
                ProjectPageHeading(title: ProjectPageTitle(projectName: model.project?.name ?? ""), onBack: onBack)
                nameRow
                colorRow
            }
            VStack(alignment: .leading, spacing: Space.section) {
                SettingsSectionHeading(
                    title: "Instructions",
                    subtitle: "Shared instructions are added to this project's sessions when they start."
                )
                editInstructionsRow
            }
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

    /// The page's one action, in the row where the mock's refresh box sits. It stays disabled, with the reason beside it,
    /// until a Questmaster session is attached.
    private var editInstructionsRow: some View {
        let availability = model.instructionsEdit
        return SettingsPageRow(title: "Shared instructions", description: instructionsCaption(availability)) {
            Button("Edit instructions", action: model.editInstructions)
                .buttonStyle(OutlineButtonStyle(width: ProjectSettingsMetrics.editButtonWidth))
                .disabled(!availability.isAvailable || model.isOpeningInstructions)
        }
        .settingsRowHighlight(model.focus == .editInstructions ? .highlighted : .rest)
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

    private func instructionsCaption(_ availability: ProjectInstructionsEditAvailability) -> String {
        switch availability {
        case .available:
            return "Opens the instructions in an editor in the attached session's terminal."
        case .unavailable(.noProject):
            return "This project is no longer listed."
        case .unavailable(.noAttachedSession):
            return "Attach a Questmaster session to edit this project's instructions."
        }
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
