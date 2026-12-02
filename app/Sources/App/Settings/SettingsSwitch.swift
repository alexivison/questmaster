import QuestmasterCore
import SwiftUI

/// The Settings switch: a capsule track with a thumb, drawn in the on and off looks `AppPalette.settingsSwitch` gives. Every
/// Settings page's switch takes it; its accessibility is the system switch's.
struct SettingsSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            let look = AppPalette.settingsSwitch(isOn: configuration.isOn)
            Capsule()
                .fill(look.track.swiftUI)
                .overlay { Capsule().strokeBorder(look.border.swiftUI, lineWidth: Token.Size.divider) }
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(look.thumb.swiftUI)
                        .frame(width: ControlHeight.chip, height: ControlHeight.chip)
                        .padding(.horizontal, Token.Size.hairline)
                }
                .frame(width: Space.group, height: Space.section)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : Token.Opacity.dimmed)
        .accessibilityRepresentation {
            Toggle(isOn: Binding(get: { configuration.isOn }, set: { configuration.isOn = $0 })) {
                configuration.label
            }
            .toggleStyle(.switch)
        }
    }
}
