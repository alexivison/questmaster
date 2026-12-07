import QuestmasterCore
import SwiftUI

/// The Display page's focus stops, top to bottom: the attached sprite's size, then the reviewer command. j and k move between them, wrapping, and exactly one stop is highlighted.
enum DisplayStop: Equatable {
    case sprite(TrackerSpriteSetting)
    case reviewer

    static let all: [DisplayStop] = TrackerSpriteSetting.allCases.map(DisplayStop.sprite) + [.reviewer]
}

/// The Display page: the tracker's sprite size, and the Watcher's reviewer command, each a group of one row. The page's stops run
/// through the size to the command (`DisplayStop`).
struct DisplaySettingsView: View {
    @ObservedObject var model: SettingsSheetModel

    var body: some View {
        SettingsPage {
            SettingsPageHeader(title: "Display", subtitle: "How the tracker and the Watcher look and behave.")
            SettingsGroup(title: "Tracker") {
                sizeRow(
                    .attached,
                    title: "Attached sprite size",
                    description: "The figure above the banner. Steps down to fit a short tracker."
                )
            }
            SettingsGroup(title: "Watcher") {
                reviewerRow
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .environment(\.formFieldHeight, SettingsMetrics.fieldHeight)
    }

    private func sizeRow(_ setting: TrackerSpriteSetting, title: String, description: String) -> some View {
        let sizes = TrackerSpriteSize.allCases
        return SettingsRow(title: title, description: description, cursor: model.displayStop == .sprite(setting)) {
            PillTabRow(
                tabs: sizes.map { size in
                    let label = size.rawValue.capitalized
                    return .init(id: size, title: label, icon: nil, help: label, accessibilityLabel: "\(title), \(label)")
                },
                selectedID: model.spriteSize(for: setting),
                focused: model.displayStop == .sprite(setting),
                spacing: SettingsMetrics.segmentSpacing,
                onSelect: { model.setSpriteSize($0, for: setting) }
            )
            .frame(width: CGFloat(sizes.count) * SettingsMetrics.segmentWidth + CGFloat(sizes.count - 1) * SettingsMetrics.segmentSpacing)
        }
    }

    private var reviewerRow: some View {
        SettingsRow(
            title: "Reviewer command",
            description: "Runs with the PR URL as its last argument.",
            cursor: model.displayStop == .reviewer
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
