import AppKit
import QuestmasterCore
import SwiftUI

/// Geometry measured from Chat Filter.svg, Filter Item.svg and Selected Filter Item.svg on the 5pt rhythm. The panel
/// is as wide as its widest row: 10 in on both sides, rows of a 20pt checkbox 10 in, then the name. Rows are 30 high,
/// the design's 28 snapped to the dropdown row height, with the header on the same band.
enum WorkerLogFilterMetrics {
    static let rowHeight = ControlHeight.control
}

/// The Action chip: "Action:" and the ticked names in bold, and its x clears the ticks. It grows with them.
struct WorkerLogChip: View {
    let summary: String
    let onClear: () -> Void

    var body: some View {
        ClearableChip(label: "Action:", accessibilityLabel: "Clear Action filter", onClear: onClear) {
            Text(summary)
                .font(AppFonts.chipValue.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .lineLimit(1)
        }
    }
}

/// The Action chip under the dock's title (`PanelHeaderMetrics`). It sits `elementGap` under the title, on the top bar's bottom edge.
struct WorkerLogChipRow: View {
    let summary: String
    let onClear: () -> Void

    var body: some View {
        WorkerLogChip(summary: summary, onClear: onClear)
            .padding(.horizontal, WorkerChatMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row of a tick dropdown: its label, whether it is ticked and, for a menu whose rows have one, its icon.
struct TickMenuItem {
    let title: String
    let isChecked: Bool
    var icon: AppIcon?
}

/// The filter's dropdown: the Action boxes on the raised surface (lighter than the dock it stands in front of), as a `TickMenuPanel`.
struct WorkerLogFilterPanel: View {
    let filter: WorkerLogFilter
    let cursor: Int
    var maxHeight: CGFloat = .infinity
    /// The row drawn under the pointer, for the renders.
    var previewHoveredRow: Int?
    let onToggle: (Int) -> Void

    var body: some View {
        TickMenuPanel(
            header: "Action",
            accessibilityLabel: "Worker Log filter",
            items: WorkerLogAction.allCases.map { TickMenuItem(title: $0.title, isChecked: filter.actions.contains($0)) },
            cursor: cursor,
            maxHeight: maxHeight,
            previewHoveredRow: previewHoveredRow,
            onToggle: onToggle
        )
    }
}

/// The Battle Report's View menu: a tick row for each kind of card content (`DashboardCardContent`), with the kind's icon, in the filter's dropdown.
struct DashboardViewPanel: View {
    let shown: Set<DashboardCardContent>
    let cursor: Int
    /// The row drawn under the pointer, for the renders.
    var previewHoveredRow: Int?
    let onToggle: (Int) -> Void

    var body: some View {
        TickMenuPanel(
            header: "View",
            accessibilityLabel: "Card content",
            items: DashboardCardContent.allCases.map { TickMenuItem(title: $0.title, isChecked: shown.contains($0), icon: AppIcon(rawValue: $0.iconName)) },
            cursor: cursor,
            previewHoveredRow: previewHoveredRow,
            onToggle: onToggle
        )
    }
}

/// A dropdown of tick rows under a header, on the raised surface. It is as tall as its rows, up to `maxHeight`, and scrolls past that, keeping the keyboard cursor in
/// view. The row under the cursor is the raised highlight; the pointer only draws the hover outline (`stateRow`). The Worker Log's Action filter and the Battle
/// Report's View menu are both this.
struct TickMenuPanel: View {
    let header: String
    let accessibilityLabel: String
    let items: [TickMenuItem]
    let cursor: Int
    var maxHeight: CGFloat = .infinity
    /// The row drawn under the pointer, for the renders.
    var previewHoveredRow: Int?
    let onToggle: (Int) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            scrolling
        }
        .fixedSize(horizontal: true, vertical: false)
        .dropdownChrome(.raised)
        // The panel is as tall as its rows and no taller than this; the frame only gives it room to hang from the top.
        .frame(maxHeight: maxHeight, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var scrolling: some View {
        ScrollViewReader { proxy in
            ListScrollView {
                content
            }
            .onAppear { reveal(cursor, with: proxy) }
            .onChange(of: cursor) { _, index in reveal(index, with: proxy) }
        }
    }

    /// Brings the cursor's row into view with the least scroll; the first and the last row bring their end of the
    /// list, header or padding and all.
    private func reveal(_ index: Int, with proxy: ScrollViewProxy) {
        guard items.indices.contains(index) else {
            return
        }
        if index == 0 {
            proxy.scrollTo(Self.topID, anchor: .top)
        } else if index == items.count - 1 {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        } else {
            proxy.scrollTo(index)
        }
    }

    private static let topID = "top"
    private static let bottomID = "bottom"

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView
                .id(Self.topID)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                TickMenuRow(
                    item: item,
                    look: RowLook.raisedPick(highlighted: index == cursor).underPointer(index == previewHoveredRow),
                    onToggle: { onToggle(index) }
                )
                .id(index)
            }
            Color.clear
                .frame(height: Space.item)
                .id(Self.bottomID)
        }
        .padding(.horizontal, Space.item)
    }

    private var headerView: some View {
        Text(header)
            .font(AppFonts.questLogBody.swiftUI)
            .foregroundStyle(AppPalette.muted.swiftUI)
            .frame(height: WorkerLogFilterMetrics.rowHeight)
    }
}

private struct TickMenuRow: View {
    let item: TickMenuItem
    let look: RowLook
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            CheckBox(isChecked: item.isChecked, markColor: look.text.color)
                .padding(.trailing, Space.item)
            if let icon = item.icon, let image = icon.image(glyphSide: ChromeMetrics.glyphSide, tint: look.icon.color) {
                Image(nsImage: image)
                    .padding(.trailing, Space.item)
            }
            Text(item.title)
                .font(AppFonts.questLogBody.swiftUI)
                .foregroundStyle(look.text.color.swiftUI)
                .lineLimit(1)
        }
        .padding(.horizontal, Space.item)
        .frame(maxWidth: .infinity, minHeight: WorkerLogFilterMetrics.rowHeight, maxHeight: WorkerLogFilterMetrics.rowHeight, alignment: .leading)
        .stateRow(look, cornerRadius: FormFieldMetrics.cornerRadius)
        .onTapGesture(perform: onToggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.isChecked ? "Checked" : "Unchecked")
        .accessibilityAddTraits(.isButton)
    }
}
