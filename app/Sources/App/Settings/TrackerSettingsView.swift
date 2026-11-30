import QuestmasterCore
import SwiftUI

struct TrackerSettingsView: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.item) {
                Text("Tracker")
                    .font(Font(AppFonts.settingsSectionTitle))
                    .foregroundStyle(AppPalette.text.swiftUI)
                SettingsSectionRule(width: SettingsMetrics.columnWidth)
            }
            sizeRow(.attached, title: "Attached sprite size")
            sizeRow(.company, title: "Workers beside master")
            Text("Sizes use whole display pixels and may step down to fit the Tracker.")
                .font(Font(AppFonts.settingsDescription))
                .foregroundStyle(AppPalette.settingsDescription.swiftUI)
        }
        .padding(.top, Space.section)
    }

    private func sizeRow(_ setting: TrackerSpriteSetting, title: String) -> some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(Font(AppFonts.settingsLabel))
                .foregroundStyle(AppPalette.text.swiftUI)
                .frame(width: SettingsMetrics.labelWidth, alignment: .leading)
            PillTabRow(
                tabs: TrackerSpriteSize.allCases.map { size in
                    let label = size.rawValue.capitalized
                    return .init(id: size, title: label, icon: nil, help: label, accessibilityLabel: "\(title), \(label)")
                },
                selectedID: model.spriteSize(for: setting),
                focused: model.focusedSpriteSetting == setting,
                onSelect: { model.setSpriteSize($0, for: setting) }
            )
        }
    }
}
