import AppKit
import QuestmasterCore
import SwiftUI

/// The Dashboard's geometry, every number in one place. The page is a list of groups (a master's row, its workers' rows under it) beside
/// a fixed detail pane. Every row, master and worker, is a header line over a body: the header runs the session's title and its facts, then a
/// rule to the Item Section at the row's right edge (`DashboardGrid`); the body is the portrait, a text column (a master's message, a worker's
/// log) and the pull request column under the section. The section and the pull request column are one fixed width at the row's right edge, so
/// their x is the same on every row.
enum DashboardLayout {
    /// The page's margin to the window's edges, and the gap between the list and the pane.
    static let inset = Space.section
    /// How far out the sidebar and the pane stand at the start of the page's arrival (and the end of its leaving), towards their own edges.
    static let entranceDistance = Space.section
    /// How far the list rises into place as the page arrives, and sinks as it leaves (`PageRise`).
    static let riseDistance = Space.item
    static let columnGap = Space.section

    /// What every row pads on all four sides. The row owns it: rows stack with no gap between them, and the group's panel has no padding of its own
    /// (the design, `Dashboard View (Master Focus)`, 2026-12-14), so a row's frame, the cursor's fill and the hover outline, is its content and this
    /// padding, and never reaches a neighbour.
    static let rowPadding = Space.item
    /// How far a worker's frame stands in from the group panel's edge on the left and on the right, and the room the panel leaves under its last
    /// worker (a master's frame fills the panel's width and starts at its top). A worker's content is so `workerInset` further in than a master's.
    static var workerInset: CGFloat { CGFloat(DashboardPageGeometry.workerInset) }
    /// The empty gap between one group and the next, outside the lit group's panel: between the first row of a group and the group above it
    /// (so a lit panel stands `groupGap` clear of its neighbours, and the text of two unlit groups is `groupGap` + 2 x `rowPadding` apart).
    static let groupGap = Space.item
    /// The group panel's corner radius, 10 as the design draws it (`rx` 9.5 on a 1 border); `Token.Radius` has no step that large. A row's frame
    /// takes it on the corners it shares with the panel (a master's top, and a lone master's bottom).
    static let groupRadius: CGFloat = 10
    /// A row's frame's corner radius (the cursor's fill and the hover outline), 5 as the design draws it (`rx` 4.5 on a 1 border): the outline is
    /// drawn inside the frame, a `Token.Size.divider` stroke in the group panel's border colour.
    static let frameRadius: CGFloat = 5
    static let rowRadius = Token.Radius.control
    /// The gap between the parts of a pane column (the pane's state line when it wraps).
    static let partSpacing = Space.row

    /// A master's round portrait (the tracker's master size) and a worker's, with the gap to the text column beside each, and the room each
    /// agent badge hangs into past the disc's left and bottom edges, which the row's padding gives it.
    static let masterPortraitDiameter: CGFloat = 50
    static let workerPortraitDiameter: CGFloat = 40
    static let portraitOverhang = TrackerPlateDesign.badgeOverhang
    static let portraitToText = Space.item
    /// The header line's height (a master's title is a size up) and the gap under it to the body.
    static let masterHeaderHeight: CGFloat = 20
    static let svgWorkerHeaderHeight: CGFloat = 16
    static let masterHeaderToBody = Space.item
    static let workerHeaderToBody = Space.row
    /// A turn's time under a portrait: the gap from the disc to it, and the line's height, 8 as the design draws it (the digits' own height; off the 5s on
    /// purpose). The room is always kept, with or without a time, so a row never changes height when a turn starts or ends.
    static let turnTimeGap = Space.item
    static let svgTurnTimeHeight: CGFloat = 8
    /// Between the items of a header line: the title, the dots, the project, the count, the model and effort.
    static let headerSpacing = Space.item

    /// A collapsed card's worker item (`DashboardCollapsedItems`, the v2 design): the frame's padding round the portrait, the portrait to its text column, the gap between
    /// the two items of a row and the card's edge to the first. The text column's three lines measure from the design's SVG: the title and the turn's time 17 (the bar stands 17
    /// under the portrait's top), the bar (`headerHealthHeight`) and `model • effort` 13, so the column is as tall as the portrait. The dot between the model and the effort is
    /// the header's (`svgHeaderDotSide`) with `itemDotGap` each side.
    static let itemPadding = CGFloat(DashboardCollapsedItems.padding)
    static let itemTextWidth = CGFloat(DashboardCollapsedItems.textWidth)
    static let itemPortraitToText = CGFloat(DashboardCollapsedItems.portraitToText)
    static let itemsInset = CGFloat(DashboardCollapsedItems.inset)
    static let itemTitleToTime = CGFloat(DashboardCollapsedItems.titleToTime)
    static let itemDotGap = CGFloat(DashboardCollapsedItems.dotGap)
    static let svgItemTitleRowHeight: CGFloat = 17
    static let svgItemRuntimeRowHeight: CGFloat = 13
    /// The title's and the runtime line's glyphs sit this far from their rows' tops (the design's baselines, measured on its PNG): optical nudges, not spacing.
    static let svgItemTitleNudge: CGFloat = -2
    static let svgItemRuntimeNudge: CGFloat = 2

    /// A collapsed card's master (`DashboardCollapsedMaster`, the v2 design): the block's text column and whole width, its gap to the message bubble, and the block's lines.
    /// The title's row is 25 (the bar stands 25 under the portrait's top), `model • effort` 17, so the pills stand 62 under the portrait's top, as drawn.
    static let blockTextWidth = CGFloat(DashboardCollapsedMaster.textWidth)
    static let blockWidth = CGFloat(DashboardCollapsedMaster.blockWidth)
    static let blockPortraitToText = CGFloat(DashboardCollapsedMaster.portraitToText)
    static let bubbleGap = CGFloat(DashboardCollapsedMaster.bubbleGap)
    static let svgBlockTitleRowHeight: CGFloat = 25
    static let svgBlockRuntimeRowHeight: CGFloat = 17
    /// The block's glyphs against the design's baselines (measured on its PNG): optical nudges, not spacing.
    static let svgBlockTimeNudge: CGFloat = -1
    static let svgBlockRuntimeNudge: CGFloat = 4
    /// Above a collapsed card's right column: the design centres its first line 15 under the workers' frames' top, and a 25 line centres 12.5 under its own.
    static let svgSideColumnTop: CGFloat = 3

    /// The health bar's height in the Item Section, and its pips' corner radius. The cells' widths are Core's (`DashboardGrid`).
    static let headerHealthHeight: CGFloat = 10
    static let headerHealthRadius: CGFloat = 2
    static let peopleGlyphSide: CGFloat = 12
    static let svgHeaderDotSide: CGFloat = 2.8

    /// The width of a cell of the Item Section, and the gap between cells (and between a cell's content and its rule).
    static func gridWidth(of cell: DashboardGrid.Cell) -> CGFloat { CGFloat(DashboardGrid.width(of: cell)) }
    static let gridGap = CGFloat(DashboardGrid.gap)
    static let gridRuleGap = CGFloat(DashboardGrid.ruleGap)
    static var sectionWidth: CGFloat { CGFloat(DashboardGrid.sectionWidth) }

    /// The group's right column (`DashboardGroupColumns`): its lines' boxes are `groupColumnWidth` wide (the Item Section's width) with `groupColumnGap` between the workers' frames
    /// and the box, `rowPadding` from the card's edge, with `groupColumnSectionGap` between the pull requests and the artifacts under them. A
    /// pull request line is `pullRequestLineHeight` tall with `pullRequestPadding` inside its hover box on every side, then the git state icon, the review icon
    /// and `CI` (the Watcher's second line), 5 apart, `pullRequestTitleGap` before `#number title`; the icons' side is `pullRequestIconSide`.
    static var groupColumnWidth: CGFloat { CGFloat(DashboardPageGeometry.groupColumnWidth) }
    static let groupColumnGap = CGFloat(DashboardPageGeometry.groupColumnGap)
    static let groupColumnSectionGap = Space.item
    static let pullRequestLineHeight: CGFloat = 25
    static let pullRequestPadding = Space.row
    static let pullRequestIconSide = Space.item
    static let pullRequestIconGap = Space.row
    static let pullRequestChecksGap = Space.row
    static let pullRequestChecksLabelGap = Space.row
    static let pullRequestTitleGap = Space.item

    /// The sessions list's width on a page `pageWidth` wide: the page's inset, the sidebar (when shown) and the right column (when open), with a column gap between each.
    static func listWidth(pageWidth: CGFloat, sidebarShown: Bool, columnShown: Bool = true, columnWidth: CGFloat = paneWidth) -> CGFloat {
        CGFloat(DashboardPageGeometry.listWidth(
            pageWidth: Double(pageWidth), sidebarShown: sidebarShown, columnShown: columnShown, columnWidth: Double(columnWidth)
        ))
    }

    /// The right column's width: the pane's, or wider with an artifact open (`DashboardPageGeometry.columnWidth`).
    static func columnWidth(viewerOpen: Bool, pageWidth: CGFloat) -> CGFloat {
        CGFloat(DashboardPageGeometry.columnWidth(viewerOpen: viewerOpen, pageWidth: Double(pageWidth)))
    }

    /// The header's pull request chips: an icon's side, in the gap between a chip's icon and its count (`Space.row`) and between chips (`Space.item`).
    static let chipIconSide = Space.item

    /// The detail pane's width and its inner margin; its sections' gaps.
    static let paneWidth = CGFloat(DashboardPageGeometry.paneWidth)
    static let paneInset = PanelMetrics.contentInset
    static let paneSpacing = Space.item
    /// What the pane leaves above or below a stop its cursor moved onto when it scrolls to it: the column's edges fade over this much.
    static let paneRevealMargin = Space.item
    static var paneContentWidth: CGFloat { paneWidth - 2 * paneInset }

    /// The message field at the pane's foot: its height (the design frame's), the gap above it, the quill's inset from the field's bottom
    /// right corner, and the status line's room. The field's bottom strip (inside its border, no fill) is the quill's own row, so the text
    /// never runs under it: the quill's height and its inset above and below. `composeBottomInset` is the room below the field, past the
    /// pane's own padding: the design leaves 25 from the field's bottom edge to the frame's (the pane's inset gives 20).
    static let composeHeight: CGFloat = 90
    static let composeSpacing = Space.row
    /// The quill's inset from the field's right edge, and above and below it (the strip is the quill's height and twice the latter).
    static let composeSendInset = Space.item
    static let composeSendVerticalInset = Space.row
    static let composeToolbarHeight = ChromeMetrics.iconHeight + 2 * composeSendVerticalInset
    static let composeBottomInset = Space.row
    static let composeStatusLines = 2

    /// The chat in a master's pane (the v8 design): the user's bubble and the agent's text both span the pane's content width, and each entry's
    /// last line holds the 20pt round avatar and the time under it (the user's right-aligned, time then avatar; the agent's left-aligned,
    /// avatar then time), the two centred on each other. The bubble's padding and radius, the agent's text standing in by the bubble's
    /// horizontal padding so both texts start at one x, the gaps between the parts, and the emblem's margin inside the user's avatar.
    static let chatAvatarDiameter = CGFloat(DashboardChatGeometry.avatarDiameter)
    /// A bubble stands this far in from its own side of the content (the user's from the right, the agent's from the left): the avatar's radius, so
    /// its outer edge is level with the avatar's centre (decided 2026-12-16; Core `DashboardChatGeometry`). Bubbles are as wide as their text.
    static let chatBubbleMargin = CGFloat(DashboardChatGeometry.bubbleMargin)
    static let chatBubblePadding = EdgeInsets(top: Space.row, leading: Space.item, bottom: Space.row, trailing: Space.item)
    /// The bubble's corner radius, 10 as the design draws it; `Token.Radius` has no step that large.
    static let chatBubbleRadius: CGFloat = 10
    static let chatTextInset = Space.item
    static let chatEmblemMargin = Space.row
    /// The gap between entries: 10 (decided 2026-12-17, the user, after trying 5; it was 20 from 2026-12-14, when the bubbles came, so a bubble
    /// and the reply under it read as separate turns).
    static let chatEntrySpacing = Space.item
    /// The text or bubble to the avatar line under it, the user's time to its avatar (and the receipt to the time), the agent's avatar to its time.
    static let chatLineGap = Space.row
    static let chatMetaGap = Space.row
    static let chatAgentTimeGap = Space.item
    /// The lines a refusal's reason may take beside the time.
    static let chatReceiptLines = 2
    /// A section's header to its content: the design puts the content about 22.8 under the header's cap line, which 7 (an SVG length, off the
    /// 5 scale) makes here. The Log's header to its body is 5: the chat's first bubble starts 22 under the cap line with it.
    static let svgSectionHeaderGap: CGFloat = 7
    static let logHeaderGap = Space.row
    /// The Log's room is at least this tall; below it the pane's column scrolls. The oldest entry fades in over `logFadeHeight` at the Log's top.
    static let logMinHeight: CGFloat = 100
    static let logFadeHeight: CGFloat = 30
    /// The figure standing in the message field (the user's design, 2026-12-11): the padding round it inside the field's border (its soles stand
    /// on the bottom one), and the gap from its slot to the text beside it.
    static let composeFigurePadding = Space.item
    static let composeFigureGap = Space.section

    /// The Artifacts section's rows (the v6 design): one line 30 high, the kind icon centred in a column at the row's left (its centre 15 from the
    /// content's edge, the title 35), then the title, the project's name in its colour and the date at the right, 10 apart. The header's gap to the
    /// first row is `artifactHeaderGap`.
    static let artifactRowHeight: CGFloat = 30
    static let artifactIconSide = Space.item + Space.row
    static let artifactIconColumn = Space.section + Space.item
    static let artifactTextGap = Space.row
    static let artifactHeaderGap = Space.item
    /// The group's artifact lines (the design `List Item`, whose lines pitch 24: rounded to the 5s): 25 high, `pullRequestPadding` inside the hover box
    /// at the left, the icon in its own column and `groupArtifactTextGap` to the title. A line's right padding is the pull request line's.
    static let groupArtifactRowHeight: CGFloat = 25
    static let groupArtifactIconColumn = artifactIconSide
    static let groupArtifactTextGap = Space.item
    /// The `+N` beside the pane's Artifacts header count (`DashboardMoreArtifacts.Shape.chip`): a box `moreHeight` tall, `moreInset` of padding each side.
    /// On a card it is an artifact line instead (`groupArtifactRowHeight`), and the gap between two cells of the grid is `groupArtifactCellGap`.
    static let moreHeight = ControlHeight.chip
    static let moreInset = Space.row
    static let groupArtifactCellGap = CGFloat(DashboardArtifactGrid.columnGap)

    /// The Log's skeleton (shown while the cursor has not rested, and while a master's first conversation read is out): ghosts of the entries it
    /// will hold, in their own shapes. A chat's are an agent's three lines over its avatar and time, the user's bubble over its time and avatar,
    /// and one more agent entry; a worker's are lines with a time column. A bar is as tall as a text line's glyphs, 5 apart on the 15 pitch.
    static let logSkeletonBarHeight = Space.item
    static let logSkeletonLineGap = Space.row
    static let logSkeletonTimeWidth: CGFloat = 40
    static let logSkeletonAgentLines: [CGFloat] = [480, 455, 330]
    static let logSkeletonUserLines: [CGFloat] = [300, 190]
    static let logSkeletonWorkerLines: [CGFloat] = [420, 360, 400, 280]
    /// The breath's two opacities, the other skeletons' (`SkeletonPulse`).
    static let logSkeletonPulseFrom = 0.5
    static let logSkeletonPulseTo = 0.7

    /// The pill (`DashboardPill`): a capsule on the `panel` fill with a hairline border, a circle at its leading end (as tall as the capsule) holding
    /// a glyph, then the content. `pillPadding` is the content's trailing margin, `pillGap` the circle's to the content and between the model's parts: all
    /// 5 (the design, 2026-12-14).
    static let pillHeight: CGFloat = 20
    static let pillPadding = Space.row
    static let pillGap = Space.row
    /// The glyphs in their circle, as the design draws them: the brain 12.5 of 20 (10 read as a plus in a circle) and the folder 14. Off the 5s on
    /// purpose: the design's sizes. The clock is `clockGlyphSide`.
    static let pillBrainGlyph: CGFloat = 12.5
    static let pillFolderGlyph: CGFloat = 14

    /// The sidebar at the page's left: its width, the gap between its rows and sections, a project row's colour bar, an Attention row's height
    /// and its portrait (the ring is drawn on its edge), and a quest row's scroll in its column (the glyph overflows the column by a little).
    static let sidebarWidth = CGFloat(DashboardPageGeometry.sidebarWidth)
    static let sidebarSpacing = Space.item
    static let projectRowHeight = ControlHeight.control
    static let projectBarWidth = Token.Size.hairline
    static let projectBarHeight: CGFloat = 10
    static let attentionRowHeight = ControlHeight.row
    static let attentionPortraitDiameter: CGFloat = 30
    static let attentionRingWidth = Token.Size.hairline
    static let questIconSide: CGFloat = 15
    static let questIconColumn: CGFloat = 12

    /// The page's bar above the list (the pane keeps its own top): the session summary at its left, the Action chip and the funnel at its
    /// right, ending where the pull request column does. Its top edge is the pane frame's, so the bar is as tall as the Action chip
    /// (the design's: the chip's outline runs from the frame's top edge down).
    static let summaryBarHeight = ControlHeight.compact
    static let summaryBarSpacing = Space.item
    static let summaryBarGap = Space.row

    /// The header line and the state lines: the clock, the age, then the state label and the turn's time.
    /// The clock glyph's side: 12, as the design draws it.
    static let clockGlyphSide: CGFloat = 12
    static let stateLineHeight: CGFloat = 19

    /// The people glyph's two persons, in its 12 unit box (the design's, `Dashboard Master Item.svg`): the front one's head and shoulders, and the back
    /// one's head and shoulder arc, which the front one cuts into.
    static var peopleFront: (head: Path, body: Path) {
        var head = Path()
        head.addEllipse(in: CGRect(x: 2.14, y: 2.47, width: 3.73, height: 3.73))
        var body = Path()
        body.move(to: CGPoint(x: 0.34, y: 11.667))
        body.addLine(to: CGPoint(x: 0.34, y: 11))
        body.addCurve(to: CGPoint(x: 1.41, y: 8.407), control1: CGPoint(x: 0.34, y: 10.028), control2: CGPoint(x: 0.72, y: 9.095))
        body.addCurve(to: CGPoint(x: 4.0, y: 7.333), control1: CGPoint(x: 2.10, y: 7.72), control2: CGPoint(x: 3.03, y: 7.333))
        body.addCurve(to: CGPoint(x: 6.59, y: 8.407), control1: CGPoint(x: 4.97, y: 7.333), control2: CGPoint(x: 5.91, y: 7.72))
        body.addCurve(to: CGPoint(x: 7.67, y: 11), control1: CGPoint(x: 7.28, y: 9.095), control2: CGPoint(x: 7.67, y: 10.028))
        body.addLine(to: CGPoint(x: 7.67, y: 11.667))
        body.closeSubpath()
        return (head, body)
    }

    static var peopleBack: Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 6.67, y: 1.33, width: 3.33, height: 3.33))
        path.move(to: CGPoint(x: 5.67, y: 11))
        path.addLine(to: CGPoint(x: 5.67, y: 10.333))
        path.addCurve(to: CGPoint(x: 6.33, y: 8.495), control1: CGPoint(x: 5.68, y: 9.664), control2: CGPoint(x: 5.91, y: 9.017))
        path.addCurve(to: CGPoint(x: 7.98, y: 7.454), control1: CGPoint(x: 6.75, y: 7.974), control2: CGPoint(x: 7.33, y: 7.607))
        path.addCurve(to: CGPoint(x: 9.92, y: 7.65), control1: CGPoint(x: 8.63, y: 7.30), control2: CGPoint(x: 9.32, y: 7.369))
        path.addCurve(to: CGPoint(x: 11.34, y: 9), control1: CGPoint(x: 10.53, y: 7.93), control2: CGPoint(x: 11.03, y: 8.405))
        return path
    }

    /// The clock glyph's face is a ring; its hands run from the centre up and to the right, as fractions of the face.
    static func clockHands(in side: CGFloat) -> Path {
        var path = Path()
        let centre = CGPoint(x: side / 2, y: side / 2)
        path.move(to: CGPoint(x: centre.x, y: side * 0.25))
        path.addLine(to: centre)
        path.addLine(to: CGPoint(x: side * 0.7, y: side * 0.6))
        return path
    }
}
