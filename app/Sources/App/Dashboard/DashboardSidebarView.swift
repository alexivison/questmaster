import AppKit
import QuestmasterCore
import SwiftUI

/// A project's row in the sidebar: a short bar in the project's colour, its name, and the live masters it holds at the right. The
/// panel fills it; the cursor (while the sidebar has the keys) and the pointer take their standard looks on top. The row of the project the
/// list is filtered to is the lasting selection and the cursor an outline (`DashboardLook.sidebarRow`).
struct DashboardProjectRowView: View, Equatable {
    let row: DashboardProjectRow
    let isActive: Bool
    let isCursor: Bool
    let areaFocused: Bool
    var previewHovered = false
    let onClick: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isActive == rhs.isActive && lhs.isCursor == rhs.isCursor && lhs.areaFocused == rhs.areaFocused
            && lhs.previewHovered == rhs.previewHovered
    }

    private var barColor: Color {
        (AppPalette.displayColor(row.color).map(TrackerNameplateColor.barLightness) ?? AppPalette.muted).swiftUI
    }

    private var look: RowLook { DashboardLook.sidebarRow(isActive: isActive, isCursor: isCursor, areaFocused: areaFocused) }

    var body: some View {
        HStack(spacing: Space.item) {
            RoundedRectangle(cornerRadius: DashboardLayout.projectBarWidth / 2)
                .fill(barColor)
                .frame(width: DashboardLayout.projectBarWidth, height: DashboardLayout.projectBarHeight)
            // The name is `textSelected` at rest (the v6 design); the active filter is the selected look's bold, cursor or not.
            Text(row.name)
                .font((look.bold ? AppFonts.chatName : AppFonts.chat).swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text("\(row.masterCount)")
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize()
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.projectRowHeight)
        .frame(maxWidth: .infinity)
        .background {
            DashboardSidebarRowSurface(look: look, previewHovered: previewHovered)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(row.masterCount)")
        .accessibilityValue(isActive ? "Filtering the list" : "")
        .accessibilityHint("Show only this project's sessions")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// A Status row: the status in brackets in its colour (Idle's is the dim one) and how many sessions are in it at the right, drawn as a project's row
/// is. A ticked status is the lasting selection (the bold), like an active project.
struct DashboardStatusRowView: View, Equatable {
    let row: DashboardStatusRow
    let isActive: Bool
    let isCursor: Bool
    let areaFocused: Bool
    var previewHovered = false
    let onClick: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isActive == rhs.isActive && lhs.isCursor == rhs.isCursor && lhs.areaFocused == rhs.areaFocused
            && lhs.previewHovered == rhs.previewHovered
    }

    private var look: RowLook { DashboardLook.sidebarRow(isActive: isActive, isCursor: isCursor, areaFocused: areaFocused) }

    var body: some View {
        HStack(spacing: Space.item) {
            DashboardBracketTag(
                label: row.bucket.label, color: TrackerRenderer.color(for: row.bucket.representativeKind),
                font: look.bold ? AppFonts.chatName : AppFonts.chat
            )
            Spacer(minLength: 0)
            Text("\(row.count)")
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize()
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.projectRowHeight)
        .frame(maxWidth: .infinity)
        .background {
            DashboardSidebarRowSurface(look: look, previewHovered: previewHovered)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.bucket.label), \(row.count)")
        .accessibilityValue(isActive ? "Filtering the list" : "")
        .accessibilityHint("Show only sessions with this status")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// An Attention row: the master's small class portrait with a ring on its edge coloured by why it is here, its title, and the reason as a state tag under
/// it. A click selects the master in the list and the pane; a double click jumps to it.
struct DashboardAttentionRowView: View, Equatable {
    let row: DashboardAttentionRow
    let isCursor: Bool
    let areaFocused: Bool
    var previewHovered = false
    /// A click with its count (1, or 2 on the second click of a double click).
    let onClick: (Int) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isCursor == rhs.isCursor && lhs.areaFocused == rhs.areaFocused && lhs.previewHovered == rhs.previewHovered
    }

    var body: some View {
        let color = AppPalette.needsYou(row.item.kind)
        HStack(spacing: Space.item) {
            ring(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                    .lineLimit(1)
                    .truncationMode(.tail)
                DashboardBracketTag(label: row.tag, color: color)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.attentionRowHeight)
        .frame(maxWidth: .infinity)
        .background {
            DashboardSidebarRowSurface(look: DashboardLook.sidebarRow(isActive: false, isCursor: isCursor, areaFocused: areaFocused), previewHovered: previewHovered)
        }
        .contentShape(Rectangle())
        .onTapGesture { onClick(1) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { onClick(2) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(row.tag)")
        .accessibilityHint("Select session; open it with a double click")
        .accessibilityAddTraits(.isButton)
    }

    private func ring(_ color: NSColor) -> some View {
        ZStack {
            if let portrait = row.portrait {
                SessionPortraitDisc(portrait: portrait, diameter: DashboardLayout.attentionPortraitDiameter)
            }
            Circle().strokeBorder(color.swiftUI, lineWidth: DashboardLayout.attentionRingWidth)
        }
        .frame(width: DashboardLayout.attentionPortraitDiameter, height: DashboardLayout.attentionPortraitDiameter)
    }
}

/// An Unrated Quests row: the quest scroll in the quest's project colour, its title and its age at the right. A click opens
/// the quest's edit form, over the page.
struct DashboardQuestRowView: View, Equatable {
    let row: DashboardQuestRow
    let isCursor: Bool
    let areaFocused: Bool
    var previewHovered = false
    let onClick: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isCursor == rhs.isCursor && lhs.areaFocused == rhs.areaFocused && lhs.previewHovered == rhs.previewHovered
    }

    /// The project's colour as its bar draws it; a quest with no listed project keeps the body text's.
    private var iconColor: NSColor {
        AppPalette.displayColor(row.color).map(TrackerNameplateColor.barLightness) ?? AppPalette.textBody
    }

    var body: some View {
        HStack(spacing: Space.item) {
            Group {
                if let image = AppIcon.questLogScroll.image(glyphSide: DashboardLayout.questIconSide, tint: iconColor) {
                    Image(nsImage: image)
                }
            }
            .frame(width: DashboardLayout.questIconColumn)
            .accessibilityHidden(true)
            Text(row.title)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text(row.age)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize()
        }
        .padding(.horizontal, Space.item)
        .frame(height: DashboardLayout.projectRowHeight)
        .frame(maxWidth: .infinity)
        .background {
            DashboardSidebarRowSurface(
                look: DashboardLook.sidebarRow(isActive: false, isCursor: isCursor, areaFocused: areaFocused), previewHovered: previewHovered
            )
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.age.isEmpty ? row.title : "\(row.title), \(row.age)")
        .accessibilityHint("Open in the Quest Log")
        .accessibilityAddTraits(.isButton)
    }
}

/// The panel-filled rounded rectangle behind a sidebar row, with the shared row look on top: the cursor while the sidebar
/// has the keys (an outline), a project filter's selection (the fill and bold), and the hover outline under the pointer.
struct DashboardSidebarRowSurface: View {
    let look: RowLook
    let previewHovered: Bool
    /// Dims the fill alone (a stale Limits row), never the outline.
    var fillOpacity = 1.0

    var body: some View {
        RoundedRectangle(cornerRadius: DashboardLayout.rowRadius)
            .fill(AppPalette.panel.swiftUI)
            .opacity(fillOpacity)
            .overlay {
                Color.clear
                    .stateRow(look.underPointer(previewHovered), cornerRadius: DashboardLayout.rowRadius)
            }
    }
}

/// The sidebar: Project (every listed project, in Settings' order, with its live masters), Status (the four buckets with their sessions), Attention (the masters that are blocked, need input, failed or are low
/// on health) and Unrated Quests (the oldest quests with no size and no type), each under the section header the pane uses, with the Limits section pinned under the scroll. It reads the store itself and is never redrawn for the page's other changes
/// (`==` says it is unchanged), so the list's rows are not touched by it.
struct DashboardSidebarView: View, Equatable {
    let store: DashboardStore
    let navigation: NavigationStore
    let onJump: (String) -> Void
    var onEditQuest: (String) -> Void = { _ in }
    /// Draws the Limits row as if the pointer were over it, for renders.
    var previewLimitsHovered = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.navigation === rhs.navigation
    }

    var body: some View {
        let sidebar = store.sidebar
        let navigator = store.navigator
        let focused = navigator.hasKeys(.sidebar, modalDrawn: navigation.isModalDrawn)
        let cursor = focused ? navigator.sidebarCursor : nil
        let filter = store.projectFilter
        let statusFilter = store.statusFilter
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
                    VStack(alignment: .leading, spacing: DashboardLayout.sidebarSpacing) {
                        if sidebar.showsProjects {
                            DashboardSectionHeader(title: "Project", trailing: "\(sidebar.projects.count)", titleColor: AppPalette.textBody)
                        }
                        ForEach(sidebar.projects) { row in
                            DashboardProjectRowView(
                                row: row, isActive: filter.contains(row.id), isCursor: cursor == .project(row.id), areaFocused: focused,
                                onClick: { click(.project(row.id), count: 1) }
                            )
                            .equatable()
                            .id(DashboardSidebarStop.project(row.id))
                        }
                        if sidebar.showsStatuses {
                            DashboardSectionHeader(title: "Status", titleColor: AppPalette.textBody)
                        }
                        ForEach(sidebar.statuses) { row in
                            DashboardStatusRowView(
                                row: row, isActive: statusFilter.contains(row.bucket), isCursor: cursor == .status(row.bucket), areaFocused: focused,
                                onClick: { click(.status(row.bucket), count: 1) }
                            )
                            .equatable()
                            .id(DashboardSidebarStop.status(row.bucket))
                        }
                        if sidebar.showsAttention {
                            DashboardSectionHeader(title: "Attention", trailing: "\(sidebar.attention.count)", titleColor: AppPalette.textBody)
                        }
                        ForEach(sidebar.attention) { row in
                            DashboardAttentionRowView(
                                row: row, isCursor: cursor == .attention(row.id), areaFocused: focused, onClick: { click(.attention(row.id), count: $0) }
                            )
                            .equatable()
                            .id(DashboardSidebarStop.attention(row.id))
                        }
                        if sidebar.showsUnrated {
                            DashboardSectionHeader(title: "Unrated Quests", trailing: "\(sidebar.unratedTotal)", titleColor: AppPalette.textBody)
                        }
                        ForEach(sidebar.unrated) { row in
                            DashboardQuestRowView(
                                row: row, isCursor: cursor == .quest(row.id), areaFocused: focused, onClick: { click(.quest(row.id), count: 1) }
                            )
                            .equatable()
                            .id(DashboardSidebarStop.quest(row.id))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onChange(of: cursor) { _, stop in
                    if let stop {
                        proxy.scrollTo(stop)
                    }
                }
            }
            DashboardLimitsSection(store: store, previewHovered: previewLimitsHovered)
        }
        .frame(width: DashboardLayout.sidebarWidth)
    }

    private func click(_ stop: DashboardSidebarStop, count: Int) {
        switch store.clickSidebar(stop, count: count) {
        case .jump(let id): onJump(id)
        case .editQuest(let id): onEditQuest(id)
        default: break
        }
    }
}
