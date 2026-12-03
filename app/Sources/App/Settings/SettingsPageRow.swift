import QuestmasterCore
import SwiftUI

/// A setting on a Settings page: its label, with an optional description under it, at the left, and its control at the
/// right, centred on the control. A field's control is `SettingsMetrics.fieldWidth` wide, which leaves the description
/// 420 to wrap in; a switch's or a button's control takes its own width.
struct SettingsPageRow<Control: View>: View {
    let title: String
    var description: String?
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.row) {
                Text(title)
                    .font(Font(AppFonts.settingsText))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                if let description {
                    Text(description)
                        .font(Font(AppFonts.settingsDetail))
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

extension View {
    /// A Settings row's keyboard highlight: the row's state look, drawn `Space.row` past each side of the row. The row's own
    /// layout keeps its text and control on the column's edges, so only the highlight extends past them.
    func settingsRowHighlight(_ look: RowLook) -> some View {
        background {
            Color.clear
                .stateRow(look, cornerRadius: Space.row)
                .padding(-Space.row)
        }
    }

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
