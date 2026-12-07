import AppKit
import QuestmasterCore
import SwiftUI

/// Settings > Projects cards, with an arrow column in arrange mode. A project's page opens from the row itself.
enum ProjectRowMetrics {
    static let height = ListItemMetrics.height
    static let rowSpacing = ListItemMetrics.spacing
    static let nameBaseline: CGFloat = 18.5
    static let pathBaseline: CGFloat = 39.5
    static let textInset = ListItemMetrics.textInset
    /// The colour bar, then the text 15 on from it.
    static let barToText = ListItemMetrics.textInset
    /// The arrow column: 30 wide, its divider at its right edge, the bar 10 past the divider.
    static let arrowColumnWidth: CGFloat = 30
    static let arrangedTextInset = arrowColumnWidth + Space.item
    static let dividerTop: CGFloat = 5
    static let dividerHeight = ListItemMetrics.height - Space.item
    static let arrowFrameHeight: CGFloat = 15
    static let arrowUpTop: CGFloat = 5
    static let arrowDownTop: CGFloat = 30
    /// The trailing glyph's square, `trailingInset` in from the row's trailing edge: the Settings icon side, which is also its
    /// hit square. The folder row's `+` sits in it.
    static let glyphSide = SettingsMetrics.sectionIconSide
    static let trailingInset = ListItemMetrics.textInset
}

/// A glyph in the row's trailing square, drawn at the Settings icon side. The square is its hit area, so a tap anywhere in it
/// is a tap on the glyph; the row's own tap still selects the row.
struct ProjectRowGlyph: View {
    let icon: AppIcon
    let color: NSColor

    var body: some View {
        Group {
            if let image = icon.image(glyphSide: ProjectRowMetrics.glyphSide, tint: color) {
                Image(nsImage: image)
            }
        }
        .frame(width: ProjectRowMetrics.glyphSide, height: ProjectRowMetrics.glyphSide)
        .contentShape(Rectangle())
    }
}

/// The row's text: a name and a path under it, `ProjectRowMetrics` baselines apart, in a frame the row gives it.
private struct ProjectRowText: View {
    let name: String
    let nameColor: NSColor
    let path: String
    let metaColor: NSColor

    var body: some View {
        ZStack(alignment: .topLeading) {
            BaselineText(name, font: AppFonts.questLogBody, color: nameColor, baseline: ProjectRowMetrics.nameBaseline)
                .lineLimit(1)
            BaselineText(ProjectPathDisplay.shortened(path, homeDirectory: NSHomeDirectory()), font: AppFonts.questLogBody, color: metaColor, baseline: ProjectRowMetrics.pathBaseline)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A row's colour bar, 5 wide and 30 tall: the project's colour, or the line colour for a folder.
private struct ProjectRowBar: View {
    let color: NSColor

    var body: some View {
        RoundedRectangle(cornerRadius: Token.Radius.dot)
            .fill(color.swiftUI)
            .frame(width: SettingsMetrics.projectBarWidth, height: SettingsMetrics.projectBarHeight)
    }
}

/// The meta text at a row's right end, 11pt in the row look's meta colour, with the gold dot before it when a draft waits.
private struct ProjectRowTrailing: View {
    let meta: String
    let marked: Bool
    let color: NSColor

    var body: some View {
        HStack(spacing: Space.item) {
            if marked {
                Circle()
                    .fill(AppPalette.accent.swiftUI)
                    .frame(width: PillTabMetrics.markDiameter, height: PillTabMetrics.markDiameter)
                    .accessibilityHidden(true)
            }
            Text(meta)
                .font(AppFonts.settingsDetail.swiftUI)
                .foregroundStyle(color.swiftUI)
                .lineLimit(1)
            ProjectRowGlyph(icon: .rowOpenChevron, color: color)
        }
    }
}

/// One project in the Projects list: a bar and its name in the project's colour, or the row look's own text without one, and its
/// folder under it; at the right its sessions and instructions, with a gold dot while its instructions have unsaved text. At rest
/// a click on the row opens its settings page; Return does the same from the highlight. Arranging puts the arrow column on its
/// left, and a click only highlights the row.
struct SettingsProjectRow: View {
    let project: TrackerProject
    let look: RowLook
    let meta: String
    /// Unsaved instructions wait on this project: the gold dot.
    let hasDraft: Bool
    let arranging: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onMove: (Int) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            if arranging {
                arrowColumn
            }
            HStack(alignment: .center, spacing: ProjectRowMetrics.barToText) {
                ProjectRowBar(color: AppPalette.projectLabel(project.color, fallback: AppPalette.line))
                ProjectRowText(name: project.name, nameColor: nameColor, path: project.path, metaColor: look.meta.color)
                ProjectRowTrailing(meta: meta, marked: hasDraft, color: look.meta.color)
            }
            .padding(.leading, arranging ? ProjectRowMetrics.arrangedTextInset : ProjectRowMetrics.textInset)
            .padding(.trailing, ProjectRowMetrics.trailingInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, minHeight: ProjectRowMetrics.height, maxHeight: ProjectRowMetrics.height, alignment: .topLeading)
        .stateRow(look, scoopRadius: ListItemMetrics.scoopRadius)
        .onTapGesture {
            if arranging {
                onSelect()
            } else {
                onOpen()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Project \(project.name), \(meta)")
    }

    /// A project's colour tints its name the way the tracker tints a project's bar; no colour leaves the row's text.
    private var nameColor: NSColor {
        AppPalette.projectLabel(project.color, fallback: look.text.color)
    }

    private var arrowColumn: some View {
        ZStack(alignment: .topLeading) {
            arrowButton(icon: .rowMoveUp, delta: -1)
                .offset(y: ProjectRowMetrics.arrowUpTop)
            arrowButton(icon: .rowMoveDown, delta: 1)
                .offset(y: ProjectRowMetrics.arrowDownTop)
            Rectangle()
                .fill(AppPalette.line.swiftUI)
                .frame(width: Token.Size.divider, height: ProjectRowMetrics.dividerHeight)
                .offset(x: ProjectRowMetrics.arrowColumnWidth, y: ProjectRowMetrics.dividerTop)
        }
        .frame(width: ProjectRowMetrics.arrowColumnWidth, height: ProjectRowMetrics.height, alignment: .topLeading)
    }

    private func arrowButton(icon: AppIcon, delta: Int) -> some View {
        Button {
            onMove(delta)
        } label: {
            Group {
                if let image = icon.image(glyphSide: ProjectRowMetrics.glyphSide, tint: look.icon.color) {
                    Image(nsImage: image)
                }
            }
            .frame(width: ProjectRowMetrics.arrowColumnWidth, height: ProjectRowMetrics.arrowFrameHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Move \(project.name) up" : "Move \(project.name) down")
    }
}

/// A folder without a project, in the project row's shape and dimmed: a line-coloured bar, its name and its path in meta text, the
/// session count at the right, and the Add link. The link and Return (or n) open Add Project with the path filled in.
struct SettingsFolderRow: View {
    let folder: TrackerUnlistedFolder
    let look: RowLook
    let onSelect: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: ProjectRowMetrics.barToText) {
            ProjectRowBar(color: AppPalette.line)
            ProjectRowText(
                name: URL(fileURLWithPath: folder.path).lastPathComponent,
                nameColor: look.text.color,
                path: folder.path,
                metaColor: look.meta.color
            )
            Text(folder.sessionLabel)
                .font(AppFonts.settingsDetail.swiftUI)
                .foregroundStyle(look.meta.color.swiftUI)
                .lineLimit(1)
            Button(action: onAdd) {
                HStack(spacing: Space.row) {
                    ProjectRowGlyph(icon: .settingsAddPlus, color: look.icon.color)
                    Text("Add")
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(look.meta.color.swiftUI)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(folder.path) as a project")
        }
        .padding(.leading, ProjectRowMetrics.textInset)
        .padding(.trailing, ProjectRowMetrics.trailingInset)
        .frame(maxWidth: .infinity, minHeight: ProjectRowMetrics.height, maxHeight: ProjectRowMetrics.height, alignment: .topLeading)
        .stateRow(look, scoopRadius: ListItemMetrics.scoopRadius)
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Folder \(folder.path), \(folder.sessionLabel)")
    }
}
