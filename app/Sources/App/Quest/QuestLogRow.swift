import AppKit
import QuestmasterCore
import SwiftUI

enum QuestLogRowMetrics {
    /// A 16pt line with 7 above and below. Rows stand with no gap between them.
    static let height = ControlHeight.control
    static let inset = Space.item
    static let partSpacing = Space.item
    static let cornerRadius = Token.Radius.control
    static let markSize: CGFloat = 5
}

/// One quest on one line of the Quest Log's list: its project's bar, its title, and its size letter at the right. The
/// selected row takes the lasting-selection look; a marked one has a diamond before its bar.
struct QuestLogRow: View {
    let quest: QuestItem
    /// The project's display colour name, "" for none.
    let projectColor: String
    let isSelected: Bool
    let isMarked: Bool

    var body: some View {
        let look = RowLook.lasting(selected: isSelected)
        let title = QuestLogPage(quest: quest).title
        HStack(spacing: QuestLogRowMetrics.partSpacing) {
            ProjectColorBar(color: projectColor)
            Text(title)
                .font((look.bold ? AppFonts.questLogRowSelected : AppFonts.questLogRow).swiftUI)
                .foregroundStyle(look.text.color.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The letter's place is kept on a row without a size, so every title ends at the same x.
            Text("M")
                .hidden()
                .overlay { Text(QuestSize(rawValue: quest.size)?.rawValue ?? "") }
                .font(AppFonts.questLogRow.swiftUI)
                .foregroundStyle(look.meta.color.swiftUI)
        }
        .padding(.horizontal, QuestLogRowMetrics.inset)
        .frame(maxWidth: .infinity, minHeight: QuestLogRowMetrics.height, maxHeight: QuestLogRowMetrics.height)
        .stateRow(look, cornerRadius: QuestLogRowMetrics.cornerRadius)
        .overlay(alignment: .leading) {
            if isMarked {
                DiamondShape()
                    .fill(AppPalette.accent.swiftUI)
                    .frame(width: QuestLogRowMetrics.markSize, height: QuestLogRowMetrics.markSize)
                    .padding(.leading, (QuestLogRowMetrics.inset - QuestLogRowMetrics.markSize) / 2)
            }
        }
        .help(title)
    }
}
