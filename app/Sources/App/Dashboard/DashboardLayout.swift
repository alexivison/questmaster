import AppKit
import QuestmasterCore
import SwiftUI

/// The Dashboard's geometry, every number in one place. The page is a list of groups (a master's row, its workers' rows under it) beside
/// a fixed detail pane. A group is a card (`DashboardGroupView`): the master's block and message bubble over the card's width, then the workers
/// at the left (a row each in an expanded card, an item each in a collapsed one) and the group's pull requests and artifacts in a column at the
/// right, at one x on every card (`DashboardSideColumn`).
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
    /// `workerIndent` is how far an expanded worker's frame stands in from the group panel's left edge, `workerInset` the room at its right with no right column and
    /// under the last worker (a master's frame fills the panel's width and starts at its top).
    static var workerInset: CGFloat { CGFloat(DashboardPageGeometry.workerInset) }
    static var workerIndent: CGFloat { CGFloat(DashboardPageGeometry.workerIndent) }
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

    /// A master's round portrait (the tracker's master size), an expanded worker's and a collapsed worker item's, with the gap from a disc to the text column beside it,
    /// and the room each agent badge hangs into past the disc's left and bottom edges, which the row's padding gives it.
    static let masterPortraitDiameter: CGFloat = 50
    static let workerPortraitDiameter: CGFloat = 30
    static let itemPortraitDiameter = CGFloat(DashboardCollapsedItems.portrait)
    static let portraitToText = Space.item
    /// An expanded worker's head (the v2 design `Type=Worker v2`): the header line's height, the gap under it to the health bar, and the gap under
    /// the head (the portrait, the line and the bar) to the log lines.
    static let svgWorkerHeaderHeight: CGFloat = 16
    /// An expanded worker's bar against where its row's stack puts it, as the design draws it: an optical nudge, not spacing.
    static let svgWorkerBarNudge: CGFloat = -2
    static let workerHeaderToBar = Space.row
    static let workerHeadToLog = Space.item
    /// Between the items of a header line: the title, the dots, the model and effort, the rule.
    static let headerSpacing = Space.item

    /// A collapsed card's worker item (`DashboardCollapsedItems`, the v2 design): the frame's padding round the portrait, what the frame holds besides its text column, the portrait to that column, the gap between
    /// the two items of a row and the card's edge to the first. The text column's three lines measure from the design's SVG: the title and the turn's time 17 (the bar stands 17
    /// under the portrait's top), the bar (`headerHealthHeight`) and `model • effort` 13, so the column is as tall as the portrait. The dot between the model and the effort is
    /// the header's (`svgHeaderDotSide`) with `itemDotGap` each side.
    static let itemPadding = CGFloat(DashboardCollapsedItems.padding)
    static let itemFixedWidth = CGFloat(DashboardCollapsedItems.fixedWidth)
    static let itemPortraitToText = CGFloat(DashboardCollapsedItems.portraitToText)
    static let itemsInset = CGFloat(DashboardCollapsedItems.inset)
    static let itemTitleToTime = CGFloat(DashboardCollapsedItems.titleToTime)
    static let itemDotGap = CGFloat(DashboardCollapsedItems.dotGap)
    /// The room under a collapsed card's last items, whose frames carry 5 of their own.
    static let collapsedBottomInset = Space.row
    static let svgItemTitleRowHeight: CGFloat = 17
    static let svgItemRuntimeRowHeight: CGFloat = 13
    /// The title's and the runtime line's glyphs sit this far from their rows' tops (the design's baselines, measured on its PNG): optical nudges, not spacing.
    static let svgItemTitleNudge: CGFloat = -2
    static let svgItemRuntimeNudge: CGFloat = 2

    /// A card's master (`DashboardMasterBlock`, the v2 design): the block's text column and whole width, and its gap to the message bubble. The title's row is 20
    /// (the bar stands 25 under the portrait's top: 5 more than the design, decided 2026-12-23, the user), and the turn's time under the portrait is centred in a row of 20.
    static let blockTextWidth = CGFloat(DashboardMasterBlock.textWidth)
    static let blockWidth = CGFloat(DashboardMasterBlock.blockWidth)
    static let blockPortraitToText = CGFloat(DashboardMasterBlock.portraitToText)
    static let bubbleGap = CGFloat(DashboardMasterBlock.bubbleGap)
    static let svgBlockTitleRowHeight: CGFloat = 20
    /// Extra room between the master's row and the workers and right column under it, in both forms (decided 2026-12-23, the user: it was too tight).
    static let masterToLower = Space.item
    /// Between two collapsed worker items side by side, and between their rows (`DashboardCollapsedItems`).
    static let collapsedItemGap = CGFloat(DashboardCollapsedItems.gap)
    static let collapsedItemRowGap = CGFloat(DashboardCollapsedItems.rowGap)
    /// Between two expanded workers' rows side by side (`DashboardExpandedWorkers`).
    static let expandedWorkerGap = CGFloat(DashboardExpandedWorkers.gap)
    /// The room between the title's row and the health bar.
    static let blockTitleToBar = Space.row
    static let svgBlockTimeRowHeight: CGFloat = 20
    /// Above a collapsed card's right column: its master's row ends 5 above where an expanded one does (the items carry that 5 themselves), and the
    /// column's first line stands where it does in an expanded card.
    static let collapsedSideColumnTop = Space.row

    /// The health bar's height, an expanded worker's width of it, and its pips' corner radius.
    static let headerHealthHeight: CGFloat = 10
    static let headerHealthWidth: CGFloat = 150
    static let headerHealthRadius: CGFloat = 2
    static let svgHeaderDotSide: CGFloat = 2.8

    /// The group's right column (`DashboardGroupColumns`, `DashboardSideColumn`): `groupColumnGap` stands between the workers' frames and it, and
    /// `groupColumnSectionGap` between the pull requests and the artifacts under them. A pull request line is `pullRequestLineHeight` tall (the
    /// design's pitch) with `pullRequestPadding` inside its hover box at the sides, then the git state icon, the review icon and `CI` (the
    /// Watcher's second line), 5 apart, `pullRequestTitleGap` before `#number title`; the icons' side is `pullRequestIconSide`.
    static let groupColumnGap = CGFloat(DashboardPageGeometry.groupColumnGap)
    static let groupColumnSectionGap = Space.item
    static let pullRequestLineHeight: CGFloat = 20
    static let pullRequestPadding = Space.row
    static let pullRequestIconSide = Space.item
    static let pullRequestChecksGap = Space.row
    static let pullRequestChecksLabelGap = Space.row
    static let pullRequestTitleGap = Space.item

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
    /// How tall the field's place grows for a master's prompt before the prompt scrolls.
    static let promptMaxHeight: CGFloat = 420
    /// What a prompt's text keeps above its rows when the rows alone would fill the box.
    static let promptMinTextHeight: CGFloat = 60
    /// What the Log keeps while a prompt's text can still give way for it.
    static let promptLogFloor: CGFloat = 60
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
    /// On a card it is an artifact line instead (`groupArtifactRowHeight`).
    static let moreHeight = ControlHeight.chip
    static let moreInset = Space.row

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
    static let listSkeletonRows = 3
    static let listSkeletonPortrait: CGFloat = 50
    static let listSkeletonLines: [CGFloat] = [160, 480]
    static let listSkeletonRowGap: CGFloat = 60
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

    /// The Limits section at the sidebar's foot: an account's row, and across it the logo, then each window's label, pips, percent and reset.
    /// A stale row dims to `limitStaleOpacity`.
    static let limitRowHeight: CGFloat = 50
    static let limitLineHeight: CGFloat = 17
    static let limitLogoSide: CGFloat = 15
    static let limitLabelWidth: CGFloat = 20
    static let limitPipsWidth: CGFloat = 100
    static let limitPipHeight: CGFloat = 10
    static let limitPipRadius: CGFloat = 2
    static let limitPercentWidth: CGFloat = 35
    static let limitResetWidth: CGFloat = 40
    static let limitStaleOpacity = 0.55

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
