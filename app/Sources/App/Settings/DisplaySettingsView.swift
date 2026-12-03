import QuestmasterCore
import SwiftUI

/// The Display page's focus stops, top to bottom: the attached sprite's size, the workers beside master's size, then the
/// reviewer command. j and k move between them, wrapping, and exactly one stop is highlighted.
enum DisplayStop: Equatable {
    case sprite(TrackerSpriteSetting)
    case reviewer

    static let all: [DisplayStop] = TrackerSpriteSetting.allCases.map(DisplayStop.sprite) + [.reviewer]
}

/// The Display page: the tracker's two sprite sizes, and the Watcher's reviewer command. Each section is a title over a rule,
/// and the page's stops run through the sizes to the command (`DisplayStop`).
struct DisplaySettingsView: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.group) {
            VStack(alignment: .leading, spacing: Space.section) {
                SettingsPageHeading(
                    title: "Display",
                    subtitle: "Sprite sizes in the tracker, and the reviewer command for the Watcher."
                )
                VStack(alignment: .leading, spacing: Space.section) {
                    SettingsSectionHeading(
                        title: "Tracker",
                        subtitle: "Sizes use whole display pixels and may step down to fit the Tracker."
                    )
                    sizeRow(
                        .attached,
                        title: "Attached sprite size",
                        description: "The sprite above the banner, for the attached master or worker."
                    )
                    sizeRow(
                        .company,
                        title: "Workers beside master",
                        description: "Small sprites for the attached master's live workers, in one row."
                    )
                }
            }
            VStack(alignment: .leading, spacing: Space.section) {
                SettingsSectionHeading(title: "Watcher")
                reviewerRow
            }
        }
    }

    private func sizeRow(_ setting: TrackerSpriteSetting, title: String, description: String) -> some View {
        SettingsPageRow(title: title, description: description) {
            PillTabRow(
                tabs: TrackerSpriteSize.allCases.map { size in
                    let label = size.rawValue.capitalized
                    return .init(id: size, title: label, icon: nil, help: label, accessibilityLabel: "\(title), \(label)")
                },
                selectedID: model.spriteSize(for: setting),
                focused: model.displayStop == .sprite(setting),
                onSelect: { model.setSpriteSize($0, for: setting) }
            )
            .frame(width: SettingsMetrics.fieldWidth)
        }
    }

    private var reviewerRow: some View {
        SettingsPageRow(
            title: "Reviewer command",
            description: "The PR URL is passed as the final argument. Clear the field to use \(PullRequestReviewerPreference.defaultCommand)."
        ) {
            FormTextField(
                text: Binding(get: { model.reviewerCommand }, set: model.setReviewerCommand),
                placeholder: PullRequestReviewerPreference.defaultCommand,
                focusNonce: model.reviewerFocusNonce,
                focused: model.displayStop == .reviewer,
                onFocusChanged: model.setReviewerEditing
            )
            .frame(width: SettingsMetrics.fieldWidth)
            .accessibilityLabel("Reviewer command")
        }
    }
}
