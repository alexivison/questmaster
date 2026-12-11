import AppKit
import QuestmasterCore
import SwiftUI

/// The Dashboard's geometry, every number in one place. The page is a list of groups (a master's row, its workers' rows under it) beside
/// a fixed detail pane. A master's row is a header line over its portrait, its text and its pull requests; a worker's is its portrait, a
/// three-line meta block, its text and its pull requests. The pull request column is one fixed width at the row's right edge, so its
/// x is the same on every row.
enum DashboardLayout {
    /// The page's margin to the window's edges, and the gap between the list and the pane.
    static let inset = Space.section
    static let columnGap = Space.section

    /// A row's padding, the gap between a row's columns, and the gap between its parts in a column.
    static let rowPadding = Space.item
    static let columnSpacing = Space.item
    static let partSpacing = Space.row
    static let groupSpacing = Space.item
    static let groupRadius = Token.Radius.card
    static let rowRadius = Token.Radius.control

    /// A master's round portrait (the tracker's master size) with the header line and the message stacked beside it, and the room its agent
    /// badge hangs into past the disc's left and bottom edges, which the row's padding gives it. A worker's disc is its plate's 45. The hairline
    /// between worker rows starts under the centre of the master's portrait (`workerRuleInset`, half of it), and the worker's portrait stands
    /// `workerPortraitInset` in from the hairline's start.
    static let masterPortraitDiameter: CGFloat = 50
    static let workerPortraitDiameter: CGFloat = 45
    static let portraitOverhang = TrackerPlateDesign.badgeOverhang
    static var workerRuleInset: CGFloat { masterPortraitDiameter / 2 }
    static let workerPortraitInset = Space.item
    static var workerIndent: CGFloat { workerRuleInset + workerPortraitInset }
    /// The master's portrait to its header line and message beside it, and the header line to the message under it.
    static let masterTextGap = Space.item
    static let masterHeaderGap = Space.row
    /// A worker's head in a row (`DashboardWorkerHead`): `DashboardPageGeometry.workerPlate` across from the disc's left edge, and the gap from it
    /// to the log column. The head stands `workerPlateTopInset` under the row's top, the log `workerTextTopInset` further down.
    static var rowPlateWidth: CGFloat { CGFloat(DashboardPageGeometry.workerPlate) }
    static let rowPlateToText = Space.item
    static let workerPlateTopInset = Space.row
    static let workerTextTopInset = Space.row
    /// A worker's head: its portrait to the title beside it, and the title's top under the portrait's, so the two lines sit on the disc.
    static let workerHeadGap = Space.item
    static let workerHeadTextTopInset = Space.row
    /// A worker's grid cells stand on the head's title line: the grid's line centred on the title's 15 line, under the head's top.
    static let workerTitleLineHeight: CGFloat = 15
    static var workerGridTopInset: CGFloat { workerHeadTextTopInset - (stateLineHeight - workerTitleLineHeight) / 2 }

    /// The health bar's height in the grid, and its pips' corner radius. The grid's cell widths are Core's (`DashboardGrid`).
    static let headerHealthHeight: CGFloat = 10
    static let headerHealthRadius: CGFloat = 2
    static let peopleGlyphSide: CGFloat = 12
    static let svgHeaderDotSide: CGFloat = 2.8

    /// The width of a grid cell, and the gap between cells.
    static func gridWidth(of cell: DashboardGrid.Cell) -> CGFloat { CGFloat(DashboardGrid.width(of: cell)) }
    static let gridGap = CGFloat(DashboardGrid.gap)
    /// The cells every row draws in a list `listWidth` wide (a narrow list drops the same ones on every row).
    static func gridCells(listWidth: CGFloat) -> [DashboardGrid.Cell] { DashboardGrid.cells(listWidth: Double(listWidth)) }
    static func gridWidth(listWidth: CGFloat) -> CGFloat { CGFloat(DashboardGrid.width(of: DashboardGrid.cells(listWidth: Double(listWidth)))) }
    static let textGutter = Space.section

    /// The sessions list's width on a page `pageWidth` wide: the page's inset, the sidebar (when shown) and the pane, with a column gap between each.
    static func listWidth(pageWidth: CGFloat, sidebarShown: Bool) -> CGFloat {
        CGFloat(DashboardPageGeometry.listWidth(pageWidth: Double(pageWidth), sidebarShown: sidebarShown))
    }

    /// The width of a worker's log column in a list `listWidth` wide: the row less its padding, the indent and plate, the gap before the
    /// column, the gutter after it and the grid. The entries wrap and cut at it (`DashboardModel.workerTextLines`).
    static func workerTextWidth(listWidth: CGFloat) -> CGFloat {
        listWidth - 2 * rowPadding - workerIndent - rowPlateWidth - rowPlateToText - textGutter - gridWidth(listWidth: listWidth)
    }

    /// The quiet line's chips: the portrait's size, the gap inside a chip, between chips and between wrapped lines, and the small health bar's size.
    static let quietPortraitDiameter: CGFloat = 25
    static let quietChipGap = Space.row
    static let quietChipSpacing = Space.section
    static let quietLineSpacing = Space.row
    static let quietChipPadding = Space.row
    static let quietHealthWidth: CGFloat = 50
    static let quietHealthHeight: CGFloat = 5
    /// The chips' counts: an icon's side, and the gap between chips of the header grid.
    static let chipIconSide = Space.item

    /// The detail pane's width and its inner margin; its sections' gaps.
    static let paneWidth = CGFloat(DashboardPageGeometry.paneWidth)
    static let paneInset = PanelMetrics.contentInset
    static let paneSpacing = Space.item
    static var paneContentWidth: CGFloat { paneWidth - 2 * paneInset }

    /// The message field at the pane's foot: its height (the design frame's), the gap above it, the quill's inset from the field's bottom
    /// right corner, and the status line's room. The field's bottom strip (inside its border, no fill) is the quill's own row, so the text
    /// never runs under it: the quill's height and its inset above and below. `composeBottomInset` is the room below the field, past the
    /// pane's own padding: the design leaves 25 from the field's bottom edge to the frame's (the pane's inset gives 20).
    static let composeHeight: CGFloat = 120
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
    static let chatAvatarDiameter: CGFloat = 20
    static let chatBubblePadding = EdgeInsets(top: Space.row, leading: Space.item, bottom: Space.row, trailing: Space.item)
    /// The bubble's corner radius, 10 as the design draws it; `Token.Radius` has no step that large.
    static let chatBubbleRadius: CGFloat = 10
    static let chatTextInset = Space.item
    static let chatEmblemMargin = Space.row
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

    /// The model pill: a capsule with an outline and no fill, a circle at its leading end (as tall as the capsule)
    /// holding the brain glyph, then the text. `pillPadding` is the text's trailing margin, `pillGap` the circle's to the text.
    static let svgPillHeight: CGFloat = 19
    static let pillPadding = Space.item
    static let pillGap = Space.row
    /// The brain in its circle, 12.5 of 20 as the design draws it (10 read as a plus in a circle). Off the 5s on purpose: the design's size.
    static let pillGlyphDiameter: CGFloat = 12.5

    /// The sidebar at the page's left: its width (the design's), the gap between its rows and sections, a project row's colour bar and the
    /// room round it, an Attention row's height and its portrait ring (the disc sits inside it, with a gap).
    static let sidebarWidth = CGFloat(DashboardPageGeometry.sidebarWidth)
    static let sidebarSpacing = Space.item
    static let projectRowHeight = ControlHeight.control
    static let projectBarWidth = Token.Size.hairline
    static let projectBarHeight: CGFloat = 10
    static let attentionRowHeight = ControlHeight.row
    static let attentionRingDiameter: CGFloat = 30
    static let attentionDiscDiameter: CGFloat = 25
    static let attentionRingWidth = Token.Size.hairline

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
