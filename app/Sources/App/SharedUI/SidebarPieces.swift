import AppKit
import QuestmasterCore
import SwiftUI

/// The pieces a sidebar is built from, the Dashboard's and the Quest Log's: a section's header, a row on its plate and a
/// project's row.
enum SidebarMetrics {
    static let spacing = Space.item
    static let rowHeight = ControlHeight.control
    static let rowRadius = Token.Radius.control
    static let projectBarWidth = Token.Size.hairline
    static let projectBarHeight: CGFloat = 10
    static let headerLineHeight: CGFloat = 19
}

/// A section's header: its title, a rule out to the right, and a count (or a time) at the right end. The pane's titles are `textSelected`;
/// a sidebar's are `textBody` (`titleColor`). The count is `line` in both, as the design draws it.
struct SectionHeader<Accessory: View>: View {
    let title: String
    var trailing: String?
    var titleColor = AppPalette.text
    /// What stands between the rule and the count (the Artifacts section's `+N`).
    let accessory: Accessory

    init(title: String, trailing: String? = nil, titleColor: NSColor = AppPalette.text, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.trailing = trailing
        self.titleColor = titleColor
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: Space.item) {
            Text(title)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(titleColor.swiftUI)
                .lineLimit(1)
                .fixedSize()
            Rectangle()
                .fill(AppPalette.lineSoftSubtle.swiftUI)
                .frame(height: Token.Size.divider)
            accessory
            if let trailing {
                Text(trailing)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.line.swiftUI)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: SidebarMetrics.headerLineHeight)
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(title: String, trailing: String? = nil, titleColor: NSColor = AppPalette.text) {
        self.init(title: title, trailing: trailing, titleColor: titleColor) { EmptyView() }
    }
}

extension View {
    /// The shell of a sidebar row: its inset, height and full width, the plate behind it, and a click over all of it.
    /// `framed` is for a row on a panel, whose own colour the plate's fill matches (`SidebarRowSurface`).
    func sidebarRow(height: CGFloat = SidebarMetrics.rowHeight, look: RowLook, framed: Bool = false, onTap: @escaping () -> Void) -> some View {
        padding(.horizontal, Space.item)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background {
                SidebarRowSurface(look: look, framed: framed)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
    }
}

/// The panel-filled rounded rectangle behind a sidebar row, with the shared row look on top: a cursor (an outline), a
/// filter's selection (the fill and bold), and the hover outline under the pointer.
struct SidebarRowSurface: View {
    let look: RowLook
    /// Dims the fill alone (a stale Limits row), never the outline.
    var fillOpacity = 1.0
    /// On a panel the fill alone would not show: the plate takes the panels' resting border and the raised shadow.
    var framed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius)
        let plate = shape
            .fill(AppPalette.panel.swiftUI)
            .opacity(fillOpacity)
            .overlay {
                if framed {
                    shape.strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
                }
            }
        Group {
            if framed {
                plate.elevation(.raised, of: shape)
            } else {
                plate
            }
        }
        .overlay {
            Color.clear
                .stateRow(look, cornerRadius: SidebarMetrics.rowRadius)
        }
    }
}

/// The short bar in a project's colour, muted without one: on a sidebar's project row and a Quest Log row.
struct ProjectColorBar: View {
    /// The project's display colour name, "" for none.
    let color: String

    var body: some View {
        RoundedRectangle(cornerRadius: SidebarMetrics.projectBarWidth / 2)
            .fill((AppPalette.displayColor(color).map(TrackerNameplateColor.barLightness) ?? AppPalette.muted).swiftUI)
            .frame(width: SidebarMetrics.projectBarWidth, height: SidebarMetrics.projectBarHeight)
    }
}

/// A project's row in a sidebar: a short bar in the project's colour, its name, and a count at the right. The row of the
/// project the surface's list is filtered to is the lasting selection (the fill and bold).
struct ProjectSidebarRow: View {
    let name: String
    /// The project's display colour name, "" for none.
    let color: String
    let count: Int
    let isActive: Bool
    let look: RowLook
    /// What a click filters the list to, for VoiceOver.
    let accessibilityHint: String
    var framed = false
    let onClick: () -> Void

    var body: some View {
        HStack(spacing: Space.item) {
            ProjectColorBar(color: color)
            // The name is `textSelected` at rest (the v6 design); the active filter is the selected look's bold, cursor or not.
            Text(name)
                .font((look.bold ? AppFonts.chatName : AppFonts.chat).swiftUI)
                .foregroundStyle(AppPalette.text.swiftUI)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text("\(count)")
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textMeta.swiftUI)
                .fixedSize()
        }
        .sidebarRow(look: look, framed: framed, onTap: onClick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(count)")
        .accessibilityValue(isActive ? "Filtering the list" : "")
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}
