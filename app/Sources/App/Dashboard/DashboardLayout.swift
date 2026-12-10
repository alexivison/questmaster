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

    /// A row's round portrait (the v6 design's sizes, larger than the plates' discs: the tracker's 50 and 40), and the room its agent badge
    /// hangs into past the disc's left and bottom edges, which the row's padding gives it. The hairline between worker rows starts under the
    /// centre of the master's portrait (`workerRuleInset`, half of it), and the worker's portrait stands `workerPortraitInset` in from the
    /// hairline's start, as the design draws it (its ring starts 12.5 in; 10 on the 5s).
    static let masterPortraitDiameter: CGFloat = 70
    static let workerPortraitDiameter: CGFloat = 45
    static let portraitOverhang = TrackerPlateDesign.badgeOverhang
    static var workerRuleInset: CGFloat { masterPortraitDiameter / 2 }
    static let workerPortraitInset = Space.item
    static var workerIndent: CGFloat { workerRuleInset + workerPortraitInset }
    /// The master's portrait to its text (the snippet beside it) and to its header line above it: 10 from the portrait's frame each way, as the
    /// design measures (the snippet starts 10 from the disc's right edge; the header's descenders end 10 above the compass diamond). The ring and
    /// diamonds draw about 3.5 past the frame, so the visible gap is less.
    static let masterTextGap = Space.item
    /// A worker's plate in a row (v10): 200 across from the disc's left edge, the model pill under it, and the gap from the plate to the log
    /// column (the design's time column starts 11 past the plate, 10 and the glyph's bearing). The plate stands `workerPlateTopInset` under the
    /// row's top, the log and pull request columns `workerTextTopInset` further down, as the design draws them. The pill's top is 5.5 under
    /// the disc (the design's, off the 5s).
    static let rowPlateWidth = CGFloat(DashboardPageGeometry.workerPlate)
    static let rowPlateToText = Space.item
    static let workerPlateTopInset = Space.row
    static let workerTextTopInset = Space.row
    static let svgRowPillGap: CGFloat = 5.5

    /// The master's header health bar (v10): 300 across and 10 high, ten pips (28.2 wide, 2 apart), between the rule and the worker count, 10
    /// from each. The worker count is a 12 point glyph of two people and the number; the dots between the header's items are 2.8 across.
    static let headerHealthWidth: CGFloat = 300
    /// The least the bar shrinks to in a narrow list (ten pips and their gaps).
    static let headerHealthMinWidth: CGFloat = 100
    static let headerHealthHeight: CGFloat = 10
    static let headerHealthRadius: CGFloat = 2
    static let peopleGlyphSide: CGFloat = 12
    static let svgHeaderDotSide: CGFloat = 2.8

    /// The pull request column's width in a list `listWidth` wide, at the row's right edge: 450 while the rows' text columns keep their floors,
    /// then down to its floor (`DashboardPageGeometry`; the titles ellipsise).
    static func pullRequestColumnWidth(listWidth: CGFloat) -> CGFloat {
        CGFloat(DashboardPageGeometry.pullRequestColumnWidth(listWidth: Double(listWidth)))
    }
    static let textGutter = Space.section
    /// A worker's pull request column stands this far left of a master's, as the design draws them (977 against 987 on its 1962 page); the log
    /// column still ends where a master's message does, so its gutter is this much shorter.
    static let workerPullRequestShift = Space.item

    /// The sessions list's width on a page `pageWidth` wide: the page's inset, the sidebar (when shown) and the pane, with a column gap between each.
    static func listWidth(pageWidth: CGFloat, sidebarShown: Bool) -> CGFloat {
        CGFloat(DashboardPageGeometry.listWidth(pageWidth: Double(pageWidth), sidebarShown: sidebarShown))
    }

    /// The width of a worker's log column in a list `listWidth` wide: the row less its padding, the indent and plate, the gap before the
    /// column, the gutter after it (it ends where a master's message does, `textGutter` short of the pull request column) and the pull
    /// request column. The entries wrap and cut at it (`DashboardModel.workerTextLines`).
    static func workerTextWidth(listWidth: CGFloat) -> CGFloat {
        listWidth - 2 * rowPadding - workerIndent - rowPlateWidth - rowPlateToText
            - (textGutter - workerPullRequestShift) - (pullRequestColumnWidth(listWidth: listWidth) + workerPullRequestShift)
    }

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
