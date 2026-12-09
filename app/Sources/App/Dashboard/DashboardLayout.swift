import AppKit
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
    /// A worker's meta block (name, model and effort, state) beside its portrait, and the gap before it.
    /// 160, so the text column after it starts where the design's does (x 295 on the page) with the portrait 10 further in.
    static let workerMetaWidth: CGFloat = 160
    static let workerMetaGap = Space.row

    /// The pull request column's width, at the row's right edge, and the gap between it and the text before it.
    static let pullRequestColumnWidth: CGFloat = 450
    static let textGutter = Space.section
    /// A worker's pull request column stands this far left of a master's, as the design draws them (977 against 987 on its 1962 page); the log
    /// column still ends where a master's message does, so its gutter is this much shorter.
    static let workerPullRequestShift = Space.item
    /// The `+N more` line's left inset: under the pull request titles' start, past the git icon.
    static let moreLabelInset = Space.section + Space.row

    /// The sessions list's width on a page `pageWidth` wide: the page's inset, the sidebar (when shown) and the pane, with a column gap between each.
    static func listWidth(pageWidth: CGFloat, sidebarShown: Bool) -> CGFloat {
        pageWidth - 2 * inset - paneWidth - columnGap - (sidebarShown ? sidebarWidth + columnGap : 0)
    }

    /// The width of a worker's log column in a list `listWidth` wide: the row less its padding, the indent and portrait, the meta block, the
    /// gap before the column, the gutter after it (it ends where a master's message does, `textGutter` short of the pull request column) and
    /// the pull request column. The entries wrap and cut at it (`DashboardModel.workerTextLines`).
    static func workerTextWidth(listWidth: CGFloat) -> CGFloat {
        listWidth - 2 * rowPadding - workerIndent - workerPortraitDiameter - workerMetaGap - workerMetaWidth - columnSpacing - (textGutter - workerPullRequestShift)
            - (pullRequestColumnWidth + workerPullRequestShift)
    }

    /// The detail pane's width and its inner margin; its sections' gaps.
    static let paneWidth: CGFloat = 480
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
    /// The Workers section's plates stand 5 apart (a pitch of 50 for a 45 plate).
    static let workerPlateGap = Space.row
    /// The Log's room is at least this tall; below it the pane's column scrolls. The oldest entry fades in over `logFadeHeight` at the Log's top.
    static let logMinHeight: CGFloat = 100
    static let logFadeHeight: CGFloat = 30

    /// The model pill: a capsule with an outline and no fill, a circle at its leading end (as tall as the capsule)
    /// holding the brain glyph, then the text. `pillPadding` is the text's trailing margin, `pillGap` the circle's to the text.
    static let pillHeight: CGFloat = 20
    static let pillPadding = Space.item
    static let pillGap = Space.row
    /// The brain in its circle, 12.5 of 20 as the design draws it (10 read as a plus in a circle). Off the 5s on purpose: the design's size.
    static let pillGlyphDiameter: CGFloat = 12.5

    /// The sidebar at the page's left: its width (the design's), the gap between its rows and sections, a project row's colour bar and the
    /// room round it, an Attention row's height and its portrait ring (the disc sits inside it, with a gap).
    static let sidebarWidth: CGFloat = 320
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
