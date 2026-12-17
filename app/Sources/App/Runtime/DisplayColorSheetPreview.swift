import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
enum DisplayColorSheetLayout {
    static let nameWidth: CGFloat = 130
    static let chipWidth: CGFloat = 60
    static let chipHeight = ControlHeight.chip
    static let rowHeight = ControlHeight.compact
    static let columnWidth: CGFloat = 320
    static let sheetSize = CGSize(width: 1020, height: 440)
}

/// Dev-only fixture for `--render-preview` (`RENDER_ONLY=display-colors`): every display colour on the window background, a row
/// per hue and a column each for the base, bright and dark versions. Each cell shows the name in the colour (the text the
/// plates and sidebar draw), the raw colour (tmux's accent and the agent input border) and the tracker bar's 80% brightness.
extension RenderPreview {
    static let displayColorSheetSize = DisplayColorSheetLayout.sheetSize

    @MainActor
    static func displayColorSheetView() -> some View {
        typealias Layout = DisplayColorSheetLayout
        let hues = Array(ThemePalette.displayColorOrder.prefix(ThemePalette.displayColorOrder.count / 3))
        func cell(_ name: String) -> some View {
            let color = AppPalette.displayColorNames[name] ?? AppPalette.muted
            return HStack(spacing: Space.item) {
                Text(name)
                    .font(AppFonts.monoSmall.swiftUI)
                    .foregroundStyle(TrackerNameplateColor.barLightness(color).swiftUI)
                    .frame(width: Layout.nameWidth, alignment: .leading)
                Rectangle().fill(color.swiftUI).frame(width: Layout.chipWidth, height: Layout.chipHeight)
                Rectangle().fill(TrackerNameplateColor.barLightness(color).swiftUI).frame(width: Layout.chipWidth, height: Layout.chipHeight)
            }
            .frame(width: Layout.columnWidth, height: Layout.rowHeight, alignment: .leading)
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(["base: name, raw, bar", "bright", "dark"], id: \.self) { title in
                    Text(title)
                        .font(AppFonts.monoSmall.swiftUI)
                        .foregroundStyle(AppPalette.muted.swiftUI)
                        .frame(width: Layout.columnWidth, height: Layout.rowHeight, alignment: .leading)
                }
            }
            ForEach(hues, id: \.self) { hue in
                HStack(spacing: 0) {
                    cell(hue)
                    cell("bright-" + hue)
                    cell("dark-" + hue)
                }
            }
            cell("none")
        }
        .padding(Space.section)
        .frame(width: Layout.sheetSize.width, height: Layout.sheetSize.height, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }
}
#endif
