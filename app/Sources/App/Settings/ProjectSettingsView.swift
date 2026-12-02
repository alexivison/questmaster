import QuestmasterCore
import SwiftUI

/// The Project settings page's layout: the display name and colour, edited in place, then the Memory section. A field saves
/// as it is left; the Memory section's switch and Edit memory action sit under them.
enum ProjectSettingsMetrics {
    /// The label column's width. The control takes what the row has left, less the gap between them.
    static let labelWidth: CGFloat = 300
    static let fieldWidth = SettingsMetrics.columnWidth - labelWidth - Space.section
    static let editButtonWidth: CGFloat = 160
    /// From the name and colour rows to the Memory heading: a group of blocks apart.
    static let blockGap = Space.group
}

/// Settings > one project. The Projects list opens it, and the sidebar lists it under Projects. It edits the project's
/// display name and colour in place, and holds the project's Memory section.
struct ProjectSettingsView: View {
    @ObservedObject var model: ProjectSettingsModel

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
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: ProjectSettingsMetrics.blockGap) {
            VStack(alignment: .leading, spacing: Space.section) {
                SettingsPageHeading(title: "Project settings")
                nameRow
                colorRow
            }
            VStack(alignment: .leading, spacing: Space.section) {
                SettingsPageHeading(
                    title: "Memory",
                    description: "The note is added to this project's sessions when they start."
                )
                memoryRow
                editMemoryRow
            }
        }
    }

    private var nameRow: some View {
        SettingsPageRow(
            title: "Display name",
            description: "The name shown in the tracker and the Projects list. Clear it to use the folder's name."
        ) {
            FormTextField(
                text: $model.nameText,
                placeholder: model.project?.defaultName ?? "Project name",
                focusNonce: model.nameNonce,
                focused: model.focus == .name,
                onFocusChanged: { editing in
                    if editing {
                        model.moveFocus(to: .name, byClick: true)
                    }
                }
            )
            .accessibilityLabel("Display name")
            .frame(width: ProjectSettingsMetrics.fieldWidth, height: ControlHeight.field)
        }
    }

    private var colorRow: some View {
        SettingsPageRow(
            title: "Color",
            description: "The color shown for this project in the tracker and other parts."
        ) {
            ModalColorInput(
                color: $model.color,
                colorFocus: $model.colorFocus,
                focused: model.focus == .color,
                onFocus: { model.moveFocus(to: .color, byClick: true) }
            )
            .frame(width: ProjectSettingsMetrics.fieldWidth, height: ControlHeight.field)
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
    /// until a managed session in this project is attached.
    private var editMemoryRow: some View {
        let availability = model.memoryEdit
        return HStack(alignment: .center, spacing: Space.section) {
            Text(memoryCaption(availability))
                .font(Font(AppFonts.settingsDescription))
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Edit memory", action: model.editMemory)
                .buttonStyle(OutlineButtonStyle(width: ProjectSettingsMetrics.editButtonWidth))
                .disabled(!availability.isAvailable || model.isOpeningMemory)
        }
        .padding(Space.row)
        .stateRow(model.focus == .editMemory ? .highlighted : .rest, cornerRadius: Space.row)
    }

    private func memoryCaption(_ availability: ProjectMemoryEditAvailability) -> String {
        switch availability {
        case .available:
            return "Opens the note in an editor in the attached session's terminal."
        case .unavailable(.noProject):
            return "This project is no longer listed."
        case .unavailable(.noManagedSession):
            return "Attach a session in this project to edit its memory."
        case .unavailable(.otherProject):
            return "The attached session is in another project."
        }
    }
}
