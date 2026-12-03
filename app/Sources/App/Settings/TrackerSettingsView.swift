import QuestmasterCore
import SwiftUI

struct TrackerSettingsView: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SettingsPageHeading(title: "Tracker")
            sizeRow(.attached, title: "Attached sprite size")
            sizeRow(.company, title: "Workers beside master")
            Text("Sizes use whole display pixels and may step down to fit the Tracker.")
                .font(Font(AppFonts.settingsDetail))
                .foregroundStyle(AppPalette.textMeta.swiftUI)
        }
    }

    private func sizeRow(_ setting: TrackerSpriteSetting, title: String) -> some View {
        SettingsPageRow(title: title) {
            PillTabRow(
                tabs: TrackerSpriteSize.allCases.map { size in
                    let label = size.rawValue.capitalized
                    return .init(id: size, title: label, icon: nil, help: label, accessibilityLabel: "\(title), \(label)")
                },
                selectedID: model.spriteSize(for: setting),
                focused: model.focusedSpriteSetting == setting,
                onSelect: { model.setSpriteSize($0, for: setting) }
            )
            .frame(width: SettingsMetrics.fieldWidth)
        }
    }
}
