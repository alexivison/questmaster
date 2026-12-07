import AppKit
import QuestmasterCore
import SwiftUI

/// The pieces every Settings page is built from, so a page added later falls into place without a design pass: the page's
/// scrolling column, its header, a group (a gold label over a rule, with rows or slots beneath), a row (label and description at the
/// left, the control at the right), the state chip, the notice mark and the quiet text button. A page uses these and nothing
/// of its own for its header, group label or row.
enum SettingsMetrics {
    static let inset = PanelMetrics.contentInset
    /// The sidebar's width, and the gap between it and the page's column.
    static let sidebarWidth: CGFloat = 200
    static let columnSpacing = Space.section + Space.item
    /// A sidebar group's label sits this far above its tabs, and the gap between tabs.
    static let sidebarTabSpacing = Space.row
    static let sidebarGroupGap = Space.section - Space.row
    static let sidebarGroupLabelInset = Space.row
    /// The sidebar's first label sits this far below the page header's top, so its capital tops share a line with the page title's:
    /// each text's cap top is its font's ascender less its cap height below the top of its line.
    static var sidebarFirstLabelTop: CGFloat {
        capTopOffset(AppFonts.settingsPageTitle) - capTopOffset(AppFonts.settingsSidebarGroup)
    }

    private static func capTopOffset(_ font: NSFont) -> CGFloat {
        font.ascender - font.capHeight
    }
    /// A section's glyph fills its tab's 20pt icon square.
    static let sectionIconSide: CGFloat = PillTabMetrics.iconSide

    /// Between a page's header and its first group, and between groups.
    static let headerGap = Space.section
    static let groupGap = Space.section + Space.item
    /// A row's padding above and below, and between its text and its control.
    static let rowPadding = Space.section - Space.row
    static let rowSpacing = Space.section
    /// What sits under a group's label (rows, slots, notes) is inset this far from the column's edge on each side, so a key
    /// cursor's fill, which spans the column exactly, has room around it.
    static let contentInset = Space.item
    /// A field's width in a row, and the height of every one-line field and stepper here.
    static let fieldWidth: CGFloat = 280
    static let stepperWidth: CGFloat = 200
    static let fieldHeight = ControlHeight.control
    /// The segmented choice's pills, 80 wide and 5 apart.
    static let segmentWidth: CGFloat = 80
    static let segmentSpacing = Space.row
    /// The status dot, and the notice mark's column.
    static let statusDotDiameter: CGFloat = 8
    static let noticeMarkWidth: CGFloat = 15
    /// The state chip keeps this width.
    static let chipMinWidth: CGFloat = 60
    /// A text button's glyph.
    static let linkGlyphSide: CGFloat = 15
    /// A project row's colour bar.
    static let projectBarWidth = Space.row
    static let projectBarHeight = ControlHeight.control
    /// The ghost of the picker's value, and the opacities the whole ghost breathes between.
    static let skeletonValueWidth: CGFloat = 40
    static let skeletonPulseFrom = 0.5
    static let skeletonPulseTo = 0.7
}

/// The sheet's size for the room its window gives it: the window's size times `windowRatio` (Notion's settings modal takes 71% of
/// its window's width and 88% of its height), at least `minimumSize` (a smaller window scales the sheet down through the modal
/// host's fit) and never more than the room. The room is the window less the modal margin on each side, so the window is the
/// room plus that margin. The page's column grows with the sheet up to `maxColumnWidth`, centred in the space right of the
/// sidebar. No room (a render, a test) is the minimum.
struct SettingsSheetLayout: Equatable {
    static let minimumSize = CGSize(width: 1000, height: 760)
    static let windowRatio = CGSize(width: 0.71, height: 0.88)
    static let maxColumnWidth: CGFloat = 800

    let sheetSize: CGSize

    init(room: CGSize?) {
        guard let room else {
            sheetSize = Self.minimumSize
            return
        }
        let margins = 2 * InWindowModal.margin
        let wanted = CGSize(
            width: (room.width + margins) * Self.windowRatio.width,
            height: (room.height + margins) * Self.windowRatio.height
        )
        sheetSize = CGSize(
            width: max(Self.minimumSize.width, min(room.width, wanted.width).rounded(.down)),
            height: max(Self.minimumSize.height, min(room.height, wanted.height).rounded(.down))
        )
    }

    /// The space right of the sidebar, inside the sheet's insets.
    var pageAreaWidth: CGFloat {
        sheetSize.width - 2 * SettingsMetrics.inset - SettingsMetrics.sidebarWidth - SettingsMetrics.columnSpacing
    }

    /// The page's content column. Long pages scroll inside it.
    var columnWidth: CGFloat {
        min(pageAreaWidth, Self.maxColumnWidth)
    }
}

private struct SettingsColumnWidthKey: EnvironmentKey {
    static let defaultValue = SettingsSheetLayout(room: nil).columnWidth
}

extension EnvironmentValues {
    /// The width of the Settings page's column in the sheet this view is drawn in.
    var settingsColumnWidth: CGFloat {
        get { self[SettingsColumnWidthKey.self] }
        set { self[SettingsColumnWidthKey.self] = newValue }
    }
}

extension View {
    /// Frames a Settings page at the column's width, top-left aligned.
    func settingsColumnFrame() -> some View {
        modifier(SettingsColumnFrame())
    }
}

private struct SettingsColumnFrame: ViewModifier {
    @Environment(\.settingsColumnWidth) private var width

    func body(content: Content) -> some View {
        content.frame(width: width, alignment: .topLeading)
    }
}

/// The straight rule under a group's label and between its rows: a 1pt `lineSoftSubtle` line across the width it is given.
struct SettingsRule: View {
    var body: some View {
        Rectangle()
            .fill(AppPalette.lineSoftSubtle.swiftUI)
            .frame(maxWidth: .infinity)
            .frame(height: Token.Size.divider)
    }
}

/// A Settings page's scrolling column, `columnWidth` wide. The page's pieces are laid out one under another; `scrollID` brings the
/// piece with that `.id` into view.
struct SettingsPage<Content: View>: View {
    @Environment(\.settingsColumnWidth) private var columnWidth
    var scrollID: AnyHashable?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .frame(width: columnWidth, alignment: .topLeading)
            }
            .onChange(of: scrollID) { _, id in
                if let id {
                    reader.scrollTo(id)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A page's header: the title (14pt bold, the selected text colour) and one 11pt meta subtitle under it, with controls at the
/// right and, for a project's page, the back arrow at the left. No rule: the sheet's chapter rule is the only one.
struct SettingsPageHeader<Title: View, Leading: View, Trailing: View>: View {
    var subtitle: String?
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var title: () -> Title
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: Space.item) {
            leading()
            VStack(alignment: .leading, spacing: Space.row) {
                title()
                    .font(AppFonts.settingsPageTitle.swiftUI)
                    .foregroundStyle(AppPalette.text.swiftUI)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.bottom, SettingsMetrics.headerGap)
    }
}

extension SettingsPageHeader where Title == Text, Leading == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(subtitle: subtitle, leading: { EmptyView() }, title: { Text(title) }, trailing: trailing)
    }
}

extension SettingsPageHeader where Title == Text, Leading == EmptyView, Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

/// A group: its label in the accent (12 semibold) with an optional meta note after it, a meta scope and an accessory at the right,
/// over a `lineSoftSubtle` rule, then its rows or slots. `groupGap` under it.
struct SettingsGroup<Accessory: View, Content: View>: View {
    let title: String
    var note: String?
    var scope: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.item) {
                Text(title)
                    .font(AppFonts.settingsGroupTitle.swiftUI)
                    .foregroundStyle(AppPalette.accent.swiftUI)
                if let note {
                    Text(note)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let scope {
                    Text(scope)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                }
                accessory()
            }
            .padding(.bottom, Space.item)
            SettingsRule()
            content()
        }
        .padding(.bottom, SettingsMetrics.groupGap)
    }
}

extension SettingsGroup where Accessory == EmptyView {
    init(title: String, note: String? = nil, scope: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, scope: scope, accessory: { EmptyView() }, content: content)
    }
}

/// A setting: its label (12pt) with an optional description (11pt meta) under it at the left, and its control at the right. Rows
/// after the first are `divided` from the one above by the group's rule. Its content is inset `contentInset` on each side; the key
/// cursor fills the row, the column's full width, and lights its text.
struct SettingsRow<Label: View, Control: View>: View {
    var description: String?
    var divided = false
    var cursor = false
    @ViewBuilder var label: () -> Label
    @ViewBuilder var control: () -> Control

    var body: some View {
        let look: RowLook = cursor ? .raisedHighlighted : .raisedRest
        HStack(alignment: .center, spacing: SettingsMetrics.rowSpacing) {
            VStack(alignment: .leading, spacing: Space.row) {
                label()
                    .font(AppFonts.settingsText.swiftUI)
                    .foregroundStyle(look.text.color.swiftUI)
                if let description {
                    Text(description)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(look.meta.color.swiftUI)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Space.item) {
                control()
            }
        }
        .settingsContentInset()
        .padding(.vertical, SettingsMetrics.rowPadding)
        .background {
            Color.clear
                .stateRow(look)
        }
        .overlay(alignment: .top) {
            if divided {
                SettingsRule()
            }
        }
    }
}

extension SettingsRow where Label == Text {
    init(title: String, description: String? = nil, divided: Bool = false, cursor: Bool = false, @ViewBuilder control: @escaping () -> Control) {
        self.init(description: description, divided: divided, cursor: cursor, label: { Text(title) }, control: control)
    }
}

/// A sub-group's heading inside a group (the Agents page's Master and Worker): 12 semibold in `textBody`, between the group's
/// gold label and a row's 12 regular label. Inset like the rows it heads.
struct SettingsSubheading: View {
    let text: String

    var body: some View {
        Text(text)
            .font(AppFonts.settingsSubheading.swiftUI)
            .foregroundStyle(AppPalette.textBody.swiftUI)
            .settingsContentInset()
    }
}

/// A slot's or setting's state as a word in the Quest Log's tag chip: only the text colour shows the state.
struct SettingsStateChip: View {
    let chip: InstructionsSlotChip

    var body: some View {
        QuestTagChip(name: chip.text, color: AppPalette.slotChipText(chip.tone), minWidth: SettingsMetrics.chipMinWidth)
    }
}

/// A warning or a note inside a group: its mark (a warning in the warn colour, a note in meta) and one 11pt line.
struct SettingsNotice<Message: View>: View {
    enum Kind {
        case warning
        case info
    }

    let kind: Kind
    @ViewBuilder var message: () -> Message

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.item) {
            Text(kind == .warning ? "!" : "i")
                .foregroundStyle((kind == .warning ? AppPalette.warn : AppPalette.textMeta).swiftUI)
                .frame(width: SettingsMetrics.noticeMarkWidth)
            message()
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(AppFonts.settingsDetail.swiftUI)
        .settingsContentInset()
    }
}

/// A caption under a group or field: 11pt meta.
struct SettingsFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(AppFonts.settingsDetail.swiftUI)
            .foregroundStyle(AppPalette.textMeta.swiftUI)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsContentInset()
    }
}

/// The quiet text button ("Open in editor"): an optional glyph and an 11pt meta label, no outline at rest, the pointer's outline
/// under it, and the disabled line colour when it can't run.
struct SettingsLinkButtonStyle: ButtonStyle {
    var glyph: AppIcon?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let tint = isEnabled ? AppPalette.textMeta : AppPalette.line
        HStack(spacing: Space.row) {
            if let glyph, let image = glyph.image(glyphSide: SettingsMetrics.linkGlyphSide, tint: tint) {
                Image(nsImage: image)
            }
            configuration.label
                .font(AppFonts.settingsDetail.swiftUI)
                .foregroundStyle(tint.swiftUI)
        }
        .padding(.horizontal, Space.row)
        .frame(height: ControlHeight.compact)
        .stateRow(.rest, cornerRadius: Space.row)
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? Token.Opacity.dimmed : 1)
    }
}

extension View {
    /// Insets content under a group's label from the column's edges, by `SettingsMetrics.contentInset` on each side.
    func settingsContentInset() -> some View {
        padding(.horizontal, SettingsMetrics.contentInset)
    }

    /// The keyboard focus ring of a settings switch: a capsule outline in the focus colour, shown while the switch has the keys.
    func settingsSwitchFocusRing(_ focused: Bool) -> some View {
        overlay {
            if focused {
                Capsule()
                    .strokeBorder(OutlineLook.field(focused: true).border.color.swiftUI, lineWidth: Token.Size.divider)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The key cursor on a button or text button inside a row: the cursor look's fill drawn `Space.row` past the control on each
    /// side, so the layout keeps its place.
    func settingsControlCursor(_ cursor: Bool) -> some View {
        let look: RowLook = cursor ? .raisedHighlighted : .raisedRest
        return background {
            Color.clear
                .stateRow(look, cornerRadius: Space.row)
                .padding(-Space.row)
        }
    }
}
