import QuestmasterCore
import SwiftUI

/// The Session health section of the Models page: the hand-off limit, one value stop. h and l (and the two buttons) step it
/// through `HealthLimitSetting.steps`; each step is saved as it is made.
struct SessionHealthSection: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SettingsSectionHeading(title: "Session health")
            SettingsPageRow(
                title: "Hand-off limit",
                description: "Health reaches 0 at this context size."
            ) {
                SettingsStepperField(
                    value: HealthLimitSetting.label(for: model.health.limit),
                    focused: model.healthLimitFocused,
                    canDecrease: HealthLimitSetting.stepped(from: model.health.limit, by: -1) != model.health.limit,
                    canIncrease: HealthLimitSetting.stepped(from: model.health.limit, by: 1) != model.health.limit,
                    accessibilityLabel: "Hand-off limit",
                    onStep: model.stepHealthLimit
                )
                .frame(width: SettingsMetrics.fieldWidth)
            }
        }
    }
}

/// A value between two step buttons, in a field's box: the minus at the left, the value centred, the plus at the right.
/// Each button is a row of its own under the pointer, and one that has nowhere to go dims.
struct SettingsStepperField: View {
    let value: String
    let focused: Bool
    let canDecrease: Bool
    let canIncrease: Bool
    let accessibilityLabel: String
    var onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            stepButton("\u{2212}", delta: -1, enabled: canDecrease)
            BaselineText(value, font: AppFonts.questLogBody, color: AppPalette.textBody, baseline: FormFieldMetrics.baseline)
                .frame(maxWidth: .infinity)
            stepButton("+", delta: 1, enabled: canIncrease)
        }
        .frame(height: ControlHeight.field)
        .fieldChrome(focused: focused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(1)
            case .decrement: onStep(-1)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ glyph: String, delta: Int, enabled: Bool) -> some View {
        BaselineText(glyph, font: AppFonts.questLogBody, color: AppPalette.textMeta, baseline: FormFieldMetrics.baseline)
            .frame(width: ControlHeight.field)
            .stateRow(.rest, cornerRadius: FormFieldMetrics.cornerRadius)
            .opacity(enabled ? 1 : Token.Opacity.dimmed)
            .onTapGesture {
                if enabled {
                    onStep(delta)
                }
            }
    }
}
