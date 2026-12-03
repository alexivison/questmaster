import QuestmasterCore
import SwiftUI

/// The straight rule under a Settings title: a 1pt `lineSoftSubtle` line across the width it is given.
struct SettingsRule: View {
    var body: some View {
        Rectangle()
            .fill(AppPalette.lineSoftSubtle.swiftUI)
            .frame(maxWidth: .infinity)
            .frame(height: Token.Size.divider)
    }
}

/// A Settings page's heading: its 14pt title, with any controls on the title's line at the right, an optional 12pt
/// subtitle under it, and the rule under both, `Space.item` apart. The page's first content sits `Space.section` under the rule.
struct SettingsPageHeading<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            HStack(alignment: .center, spacing: Space.item) {
                Text(title)
                    .font(Font(AppFonts.settingsPageTitle))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                Spacer()
                trailing()
            }
            if let subtitle {
                Text(subtitle)
                    .font(Font(AppFonts.settingsText))
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
            }
            SettingsRule()
        }
    }
}

extension SettingsPageHeading where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

/// A Settings section's heading: its 12pt title, an optional 11pt subtitle under it, and the rule under both, `Space.item`
/// apart. The section's first content sits `Space.section` under the rule.
struct SettingsSectionHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            Text(title)
                .font(Font(AppFonts.settingsText))
                .foregroundStyle(AppPalette.textBody.swiftUI)
            if let subtitle {
                Text(subtitle)
                    .font(Font(AppFonts.settingsDetail))
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
            }
            SettingsRule()
        }
    }
}
