import QuestmasterCore
import SwiftUI

/// A setting on a Settings page: its label and description on the left, its control at the right, centred on the control.
/// The Enable Agent row and the project and memory pages' rows share this shape.
struct SettingsPageRow<Control: View>: View {
    let title: String
    let description: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.row) {
                Text(title)
                    .font(Font(AppFonts.settingsLabel))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                Text(description)
                    .font(Font(AppFonts.settingsDescription))
                    .foregroundStyle(AppPalette.settingsDescription.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

/// A Settings page's heading: its title, an optional description, and the vine-ended rule under them, as the Watcher's
/// heading is drawn.
struct SettingsPageHeading: View {
    let title: String
    var description: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            Text(title)
                .font(Font(AppFonts.settingsSectionTitle))
                .foregroundStyle(AppPalette.text.swiftUI)
            if let description {
                Text(description)
                    .font(Font(AppFonts.settingsDescription))
                    .foregroundStyle(AppPalette.settingsDescription.swiftUI)
            }
            SettingsSectionRule(width: SettingsMetrics.columnWidth)
        }
    }
}

extension View {
    /// The keyboard focus ring of a settings switch: a capsule outline in the focus colour, shown while the switch has the keys.
    func settingsSwitchFocusRing(_ focused: Bool) -> some View {
        overlay {
            if focused {
                Capsule()
                    .strokeBorder(OutlineLook.field(focused: true).border.color.swiftUI, lineWidth: Token.Size.divider)
                    .allowsHitTesting(false)
            }
        }
    }
}
