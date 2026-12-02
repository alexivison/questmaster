import AppKit
import QuestmasterCore
import SwiftUI

/// The Memory page's layout: the global switch, then the Disabled and Enabled lists side by side, divided by a rule. Each
/// project's arrow moves it to the other list. The lists dim while the global switch is off.
enum MemoryPageMetrics {
    /// The Disabled list's width. The Enabled list takes the rest, past the divider's gap.
    static let disabledWidth: CGFloat = 320
    static let dividerGap = Space.item
}

struct MemoryPageView: View {
    @ObservedObject var model: MemoryPageModel

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsPageHeading(
                        title: "Memory",
                        description: "Edit the settings for how memory is handled in Questmaster"
                    )
                    .padding(.bottom, Space.section)
                    globalRow
                        .padding(.bottom, Space.group)
                    lists
                }
                .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
            }
            .onChange(of: model.highlighted) { _, row in
                reader.scrollTo(row)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var globalRow: some View {
        SettingsPageRow(
            title: "Enable memory feature",
            description: "Turning this off stops every project's note from being added to its sessions."
        ) {
            Toggle("Enable memory feature", isOn: Binding(
                get: { !model.globalDisabled },
                set: { _ in model.toggleGlobal() }
            ))
            .labelsHidden()
            .toggleStyle(SettingsSwitchStyle())
            .settingsSwitchFocusRing(model.highlighted == .globalSwitch)
            .disabled(model.isSaving)
        }
        .id(MemoryPageRow.globalSwitch)
    }

    private var lists: some View {
        HStack(alignment: .top, spacing: 0) {
            column(title: "Disabled", projects: model.lists.disabled, toEnabled: true)
                .frame(width: MemoryPageMetrics.disabledWidth, alignment: .topLeading)
            column(title: "Enabled", projects: model.lists.enabled, toEnabled: false)
                .padding(.leading, MemoryPageMetrics.dividerGap)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(AppPalette.line.swiftUI)
                        .frame(width: Token.Size.divider)
                }
        }
        .opacity(model.listsActive ? 1 : Token.Opacity.dimmed)
        .allowsHitTesting(model.listsActive)
    }

    /// One list: its title over a rule, then a row per project in the user's order.
    private func column(title: String, projects: [TrackerProject], toEnabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.item) {
            Text(title)
                .font(Font(AppFonts.settingsLabel))
                .foregroundStyle(AppPalette.textBody.swiftUI)
            Rectangle()
                .fill(AppPalette.line.swiftUI)
                .frame(height: Token.Size.divider)
            ForEach(projects) { project in
                chip(project, toEnabled: toEnabled)
            }
        }
    }

    /// A project's row: its name, with the arrow that names the list it moves to.
    private func chip(_ project: TrackerProject, toEnabled: Bool) -> some View {
        let row = MemoryPageRow.project(project.id)
        let selected = model.highlighted == row
        let destination = toEnabled ? "Enabled" : "Disabled"
        return PillTab(
            title: toEnabled ? "\(project.name) →" : "← \(project.name)",
            icon: nil,
            look: selected ? .tabSelected : .tabRest,
            selected: selected,
            help: "Move \(project.name) to \(destination)",
            accessibilityLabel: "Move \(project.name) to \(destination)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.moveProject(project.id, toEnabled: toEnabled) }
        .id(row)
    }
}
