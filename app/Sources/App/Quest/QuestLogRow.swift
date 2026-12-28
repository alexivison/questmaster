import AppKit
import QuestmasterCore
import SwiftUI

enum QuestLogRowMetrics {
    /// Every row keeps the same height, including quests without tags. Its lower line holds tags and the project.
    static let height = ListItemMetrics.height
    static let spacing = ListItemMetrics.spacing
    static let titleHeight = ControlHeight.compact
    static let titleBaseline: CGFloat = 17
    static let projectBaseline: CGFloat = 16
    static let textInset = ListItemMetrics.textInset
    static let cornerRadius = Token.Radius.control
    static let markSize: CGFloat = 5
}

/// One quest in the Quest Log's list: its title, then its tag chips at the left and its project's name at the right. The
/// selected row takes the lasting-selection look; a marked one has a diamond beside its title.
struct QuestLogRow: View {
    let quest: QuestItem
    let projectName: String
    /// The project's display colour name, "" for none.
    let projectColor: String
    let isSelected: Bool
    let isMarked: Bool

    var body: some View {
        let look = RowLook.lasting(selected: isSelected)
        let chips = QuestDisplayState.tagChipNames(for: quest)
        VStack(alignment: .leading, spacing: 0) {
            BaselineText(
                QuestLogPage(quest: quest, project: "").title,
                font: look.bold ? AppFonts.questLogRowSelected : AppFonts.questLogRow,
                color: look.text.color,
                baseline: QuestLogRowMetrics.titleBaseline
            )
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: QuestLogRowMetrics.titleHeight, maxHeight: QuestLogRowMetrics.titleHeight, alignment: .topLeading)
            HStack(alignment: .top, spacing: Space.item) {
                chipRow(chips)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                BaselineText(
                    projectName,
                    font: AppFonts.monoSmall,
                    color: AppPalette.projectLabel(projectColor, fallback: look.meta.color),
                    baseline: QuestLogRowMetrics.projectBaseline
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            }
            .frame(height: QuestTagChipMetrics.height, alignment: .top)
        }
        .padding(.horizontal, QuestLogRowMetrics.textInset)
        .frame(maxWidth: .infinity, minHeight: QuestLogRowMetrics.height, maxHeight: QuestLogRowMetrics.height, alignment: .topLeading)
        .stateRow(look, cornerRadius: QuestLogRowMetrics.cornerRadius)
        .overlay(alignment: .topLeading) {
            if isMarked {
                DiamondShape()
                    .fill(AppPalette.accent.swiftUI)
                    .frame(width: QuestLogRowMetrics.markSize, height: QuestLogRowMetrics.markSize)
                    .padding(.leading, (QuestLogRowMetrics.textInset - QuestLogRowMetrics.markSize) / 2)
                    .padding(.top, (QuestLogRowMetrics.titleHeight - QuestLogRowMetrics.markSize) / 2)
            }
        }
    }

    private func chipRow(_ names: [String]) -> some View {
        HStack(spacing: QuestTagChipMetrics.spacing) {
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                QuestTagChip(name: name)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(names.joined(separator: ", "))
    }
}
