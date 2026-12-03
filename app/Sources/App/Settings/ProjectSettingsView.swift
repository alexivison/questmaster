import QuestmasterCore
import SwiftUI

/// The Project settings page's layout: the display name and colour, edited in place, then the Memory section. A name saves
/// when its typing ends, and a colour saves as it is picked; the Memory section's switch and Edit memory action sit under them.
enum ProjectSettingsMetrics {
    static let editButtonWidth: CGFloat = 160
    /// From the name and colour rows to the Memory section, and from the Memory section to the Delete row: a group of blocks apart.
    static let blockGap = Space.group
}

/// Settings > one project. The Projects list opens it, and the sidebar lists it under Projects. Its breadcrumb goes back to the
/// list. It edits the project's display name and colour in place, holds the Memory section, and ends with the Delete row.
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
                    title: "Memory",
                    subtitle: "The note is added to this project's sessions when they start."
                )
                memoryRow
                editMemoryRow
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

    private var memoryRow: some View {
        SettingsPageRow(
            title: "Enable Memory",
            description: "Disabling memory stops this project's note from being added to its sessions."
        ) {
            Toggle("Enable Memory", isOn: Binding(
                get: { model.project?.memoryDisabled == false },
                set: { _ in model.toggleMemory() }
            ))
            .labelsHidden()
            .toggleStyle(SettingsSwitchStyle())
            .settingsSwitchFocusRing(model.focus == .memory)
            .disabled(model.isSavingMemory)
        }
    }

    /// The page's one action, in the row where the mock's refresh box sits. It stays disabled, with the reason beside it,
    /// until a Questmaster session is attached.
    private var editMemoryRow: some View {
        let availability = model.memoryEdit
        return HStack(alignment: .center, spacing: Space.section) {
            Text(memoryCaption(availability))
                .font(Font(AppFonts.settingsDetail))
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Edit memory", action: model.editMemory)
                .buttonStyle(OutlineButtonStyle(width: ProjectSettingsMetrics.editButtonWidth))
                .disabled(!availability.isAvailable || model.isOpeningMemory)
        }
        .padding(Space.row)
        .stateRow(model.focus == .editMemory ? .highlighted : .rest, cornerRadius: Space.row)
    }

    /// The page's last row: the project's removal, with its one line and a red Delete. Return on the stop, or the button,
    /// asks first, and the confirmation names the project.
    private var deleteRow: some View {
        SettingsPageRow(
            title: "Delete project",
            description: "Removes this project from the Projects list and the tracker. Its sessions, quests and memory note are kept."
        ) {
            Button("Delete", action: model.requestDelete)
                .buttonStyle(DangerButtonStyle(width: ProjectSettingsMetrics.editButtonWidth))
                .disabled(model.isDeleting)
        }
        .padding(Space.row)
        .stateRow(model.focus == .delete ? .highlighted : .rest, cornerRadius: Space.row)
    }

    private func memoryCaption(_ availability: ProjectMemoryEditAvailability) -> String {
        switch availability {
        case .available:
            return "Opens the note in an editor in the attached session's terminal."
        case .unavailable(.noProject):
            return "This project is no longer listed."
        case .unavailable(.noAttachedSession):
            return "Attach a Questmaster session to edit this project's memory."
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
