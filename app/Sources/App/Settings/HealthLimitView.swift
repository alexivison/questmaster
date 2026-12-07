import QuestmasterCore
import SwiftUI

/// The Session health section of the Models page: the hand-off limit and the budget, each one value stop. h and l (and the
/// two buttons) step the limit through `HealthLimitSetting.steps` and the budget through `HealthBudgetSetting.range`; each
/// step is saved as it is made.
struct SessionHealthSection: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SettingsSectionHeading(title: "Session health")
            healthRow(
                .limit,
                title: "Hand-off limit",
                description: "The size of one full context.",
                value: HealthLimitSetting.label(for: model.health.limit)
            )
            healthRow(
                .budget,
                title: "Budget",
                description: "Health reaches 0 after this many full contexts, summarised ones included.",
                value: "\(model.health.budget)"
            )
        }
    }

    private func healthRow(_ stop: HealthStop, title: String, description: String, value: String) -> some View {
        SettingsPageRow(title: title, description: description) {
            SettingsStepperField(
                value: value,
                focused: model.healthStop == stop,
                canDecrease: model.health.stepped(stop, by: -1) != model.health.value(of: stop),
                canIncrease: model.health.stepped(stop, by: 1) != model.health.value(of: stop),
                accessibilityLabel: title,
                onStep: { model.stepHealth(stop, $0) }
            )
            .frame(width: SettingsMetrics.fieldWidth)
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
