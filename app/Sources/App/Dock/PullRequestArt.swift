import QuestmasterCore
import SwiftUI

/// Path data copied from `Session Detail Dock.svg` (the Watcher panel) in its own coordinates, one icon per
/// design glyph: the four git states and the three review rings. Each icon's `origin` is its 15 x 15 box's top-left
/// corner in the SVG, so the paths parse shifted into the box. The git icons are 1pt round-capped strokes; the rings are
/// fills. The comment bubble is the fourth icon of `PR Status.svg`, drawn in a 20pt box and scaled into the slot.
/// The shared git-state mapping supplies the same colours to the Watcher and tracker.
struct PullRequestIcon {
    typealias Piece = (origin: CGPoint, d: String)

    static let side: CGFloat = 15
    /// The box `PR Status.svg` draws its glyphs in; its paths scale by `side / statusBoxSide` to the slot.
    static let statusBoxSide: CGFloat = 20

    let isStroked: Bool
    let paths: [Path]

    private init(isStroked: Bool, pieces: [Piece], scale: CGFloat = 1) {
        self.isStroked = isStroked
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        paths = pieces.map { SVGPath.parse($0.d, dx: -$0.origin.x, dy: -$0.origin.y).applying(transform) }
    }

    private init(isStroked: Bool, origin: CGPoint, scale: CGFloat = 1, _ data: [String]) {
        self.init(isStroked: isStroked, pieces: data.map { (origin, $0) }, scale: scale)
    }

    static let gitOpen = PullRequestIcon(isStroked: true, origin: CGPoint(x: 26, y: 62), [
        "M39.3594 73.7188C39.3594 74.6248 38.6248 75.3594 37.7188 75.3594C36.8127 75.3594 36.0781 74.6248 36.0781 73.7188C36.0781 72.8127 36.8127 72.0781 37.7188 72.0781C38.6248 72.0781 39.3594 72.8127 39.3594 73.7188Z",
        "M30.9219 73.7188C30.9219 74.6248 30.1873 75.3594 29.2812 75.3594C28.3752 75.3594 27.6406 74.6248 27.6406 73.7188C27.6406 72.8127 28.3752 72.0781 29.2812 72.0781C30.1873 72.0781 30.9219 72.8127 30.9219 73.7188Z",
        "M30.9219 65.2812C30.9219 66.1873 30.1873 66.9219 29.2812 66.9219C28.3752 66.9219 27.6406 66.1873 27.6406 65.2812C27.6406 64.3752 28.3752 63.6406 29.2812 63.6406C30.1873 63.6406 30.9219 64.3752 30.9219 65.2812Z",
        "M34.6719 63.6406L33.2656 65.5156L34.6719 67.3906M37.4844 71.6094V66.9219C37.4844 65.9844 37.0156 65.5156 36.0781 65.5156H34.2031M29.5156 67.3906V71.6094",
    ])
    static let gitDraft = PullRequestIcon(isStroked: true, origin: CGPoint(x: 26, y: 104), [
        "M39.3594 115.719C39.3594 116.625 38.6248 117.359 37.7188 117.359C36.8127 117.359 36.0781 116.625 36.0781 115.719C36.0781 114.813 36.8127 114.078 37.7188 114.078C38.6248 114.078 39.3594 114.813 39.3594 115.719Z",
        "M30.9219 115.719C30.9219 116.625 30.1873 117.359 29.2812 117.359C28.3752 117.359 27.6406 116.625 27.6406 115.719C27.6406 114.813 28.3752 114.078 29.2812 114.078C30.1873 114.078 30.9219 114.813 30.9219 115.719Z",
        "M30.9219 107.281C30.9219 108.187 30.1873 108.922 29.2812 108.922C28.3752 108.922 27.6406 108.187 27.6406 107.281C27.6406 106.375 28.3752 105.641 29.2812 105.641C30.1873 105.641 30.9219 106.375 30.9219 107.281Z",
        "M33.2656 106.578H33.7344M36.0781 106.578H36.5469M37.9531 108.922V108.453M37.9531 111.266V111.734M29.5156 109.391V113.609",
    ])
    static let gitMerged = PullRequestIcon(isStroked: true, origin: CGPoint(x: 26, y: 146), [
        "M31.8594 149.281C31.8594 150.187 31.1248 150.922 30.2188 150.922C29.3127 150.922 28.5781 150.187 28.5781 149.281C28.5781 148.375 29.3127 147.641 30.2188 147.641C31.1248 147.641 31.8594 148.375 31.8594 149.281Z",
        "M31.8594 157.719C31.8594 158.625 31.1248 159.359 30.2188 159.359C29.3127 159.359 28.5781 158.625 28.5781 157.719C28.5781 156.813 29.3127 156.078 30.2188 156.078C31.1248 156.078 31.8594 156.813 31.8594 157.719Z",
        "M39.3594 153.969C39.3594 154.875 38.6248 155.609 37.7188 155.609C36.8127 155.609 36.0781 154.875 36.0781 153.969C36.0781 153.063 36.8127 152.328 37.7188 152.328C38.6248 152.328 39.3594 153.063 39.3594 153.969Z",
        "M30.4531 155.609V151.391C31.3906 153.266 32.3281 154.203 35.6094 154.203",
    ])
    /// The SVG's closed icon is cut off by its list's clip, which dropped its two lower circles; they are the open icon's.
    static let gitClosed = PullRequestIcon(isStroked: true, pieces: [
        (CGPoint(x: 26, y: 272), "M30.9219 275.281C30.9219 276.187 30.1873 276.922 29.2812 276.922C28.3752 276.922 27.6406 276.187 27.6406 275.281C27.6406 274.375 28.3752 273.641 29.2812 273.641C30.1873 273.641 30.9219 274.375 30.9219 275.281Z"),
        (CGPoint(x: 26, y: 272), "M37.4844 278.797V281.609M29.5156 277.391V281.609"),
        (CGPoint(x: 26, y: 272), "M39.3594 273.641L37.7188 275.281M37.7188 275.281L36.0781 276.922M37.7188 275.281L36.0781 273.641M37.7188 275.281L39.3594 276.922"),
        (CGPoint(x: 26, y: 62), "M30.9219 73.7188C30.9219 74.6248 30.1873 75.3594 29.2812 75.3594C28.3752 75.3594 27.6406 74.6248 27.6406 73.7188C27.6406 72.8127 28.3752 72.0781 29.2812 72.0781C30.1873 72.0781 30.9219 72.8127 30.9219 73.7188Z"),
        (CGPoint(x: 26, y: 62), "M39.3594 73.7188C39.3594 74.6248 38.6248 75.3594 37.7188 75.3594C36.8127 75.3594 36.0781 74.6248 36.0781 73.7188C36.0781 72.8127 36.8127 72.0781 37.7188 72.0781C38.6248 72.0781 39.3594 72.8127 39.3594 73.7188Z"),
    ])
    static let ringChanges = PullRequestIcon(isStroked: false, origin: CGPoint(x: 51, y: 62), [
        "M58.3664 76.9927C62.4324 76.9927 65.7328 73.634 65.7328 69.4963C65.7328 65.3587 62.4324 62 58.3664 62C54.3004 62 51 65.3587 51 69.4963C51 73.634 54.3004 76.9927 58.3664 76.9927ZM58.3664 75.7433C54.9721 75.7433 52.2277 72.9506 52.2277 69.4963C52.2277 66.0421 54.9721 63.2494 58.3664 63.2494C61.7607 63.2494 64.505 66.0421 64.505 69.4963C64.505 72.9506 61.7607 75.7433 58.3664 75.7433Z",
        "M56.3154 72.4214L61.2335 67.4092C61.349 67.2989 61.4069 67.1593 61.4069 66.9976C61.4069 66.6742 61.1468 66.417 60.8291 66.417C60.6702 66.417 60.5402 66.4758 60.4319 66.5934L55.4921 71.5909C55.3837 71.7085 55.3187 71.8408 55.3187 72.0099C55.3187 72.3405 55.5787 72.6052 55.8965 72.6052C56.0698 72.6052 56.207 72.5316 56.3154 72.4214ZM60.4174 72.4214C60.5258 72.5316 60.663 72.6052 60.8291 72.6052C61.1468 72.6052 61.4069 72.3405 61.4069 72.0099C61.4069 71.8408 61.349 71.7085 61.2335 71.5909L56.3009 66.5934C56.1926 66.4758 56.0554 66.417 55.8965 66.417C55.5787 66.417 55.3187 66.6742 55.3187 66.9976C55.3187 67.1593 55.3837 67.2989 55.4921 67.4092L60.4174 72.4214Z",
    ])
    static let ringWaiting = PullRequestIcon(isStroked: false, origin: CGPoint(x: 51, y: 104), [
        "M58.3664 118.993C62.4324 118.993 65.7328 115.634 65.7328 111.496C65.7328 107.359 62.4324 104 58.3664 104C54.3004 104 51 107.359 51 111.496C51 115.634 54.3004 118.993 58.3664 118.993ZM58.3664 117.743C54.9721 117.743 52.2277 114.951 52.2277 111.496C52.2277 108.042 54.9721 105.249 58.3664 105.249C61.7607 105.249 64.505 108.042 64.505 111.496C64.505 114.951 61.7607 117.743 58.3664 117.743Z",
    ])
    /// The speech bubble a commented review shows, from `PR Status.svg`'s fourth icon: one filled path, drawn in the neutral
    /// grey `AppPalette.controlBorder` that the design gives it, in place of the waiting ring.
    static let comment = PullRequestIcon(isStroked: false, origin: CGPoint(x: 117, y: 21), scale: side / statusBoxSide, [
        "M122.489 41.0001C122.926 41.0001 123.229 40.7634 123.774 40.2717L126.853 37.4771H132.582C135.242 37.4771 136.67 35.9751 136.67 33.3077V26.3346C136.67 23.6673 135.242 22.1653 132.582 22.1653H121.087C118.428 22.1653 117 23.6582 117 26.3346V33.3077C117 35.9841 118.428 37.4771 121.087 37.4771H121.516V39.8439C121.516 40.5449 121.864 41.0001 122.489 41.0001ZM122.855 39.3342V36.6941C122.855 36.2026 122.667 36.0114 122.185 36.0114H121.087C119.285 36.0114 118.437 35.0738 118.437 33.2987V26.3346C118.437 24.5595 119.285 23.6309 121.087 23.6309H132.582C134.376 23.6309 135.233 24.5595 135.233 26.3346V33.2987C135.233 35.0738 134.376 36.0114 132.582 36.0114H126.799C126.299 36.0114 126.05 36.0842 125.71 36.4393L122.855 39.3342Z",
    ])
    static let ringApproved = PullRequestIcon(isStroked: false, origin: CGPoint(x: 51, y: 146), [
        "M58.3664 160.993C62.4324 160.993 65.7328 157.634 65.7328 153.496C65.7328 149.359 62.4324 146 58.3664 146C54.3004 146 51 149.359 51 153.496C51 157.634 54.3004 160.993 58.3664 160.993ZM58.3664 159.743C54.9721 159.743 52.2277 156.951 52.2277 153.496C52.2277 150.042 54.9721 147.249 58.3664 147.249C61.7607 147.249 64.505 150.042 64.505 153.496C64.505 156.951 61.7607 159.743 58.3664 159.743Z",
        "M57.572 156.987C57.8104 156.987 58.0126 156.87 58.157 156.642L61.4574 151.358C61.5369 151.211 61.6308 151.049 61.6308 150.887C61.6308 150.557 61.3419 150.344 61.0386 150.344C60.858 150.344 60.6774 150.461 60.5403 150.674L57.5431 155.569L56.1204 153.695C55.9471 153.46 55.7882 153.401 55.586 153.401C55.2755 153.401 55.0299 153.658 55.0299 153.981C55.0299 154.143 55.0949 154.297 55.196 154.437L56.9582 156.642C57.1387 156.884 57.3337 156.987 57.572 156.987Z",
    ])
}

/// One design icon in its 15 x 15 box, drawn in `color`.
struct PullRequestIconView: View {
    let icon: PullRequestIcon
    let color: NSColor
    /// The slot's side: the icon draws in its 15 box and scales into it (the Battle Report's rows draw it at 10).
    var side = PullRequestIcon.side

    var body: some View {
        ZStack {
            ForEach(Array(icon.paths.enumerated()), id: \.offset) { _, path in
                if icon.isStroked {
                    path.stroke(color.swiftUI, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                } else {
                    path.fill(color.swiftUI)
                }
            }
        }
        .frame(width: PullRequestIcon.side, height: PullRequestIcon.side)
        .scaleEffect(side / PullRequestIcon.side)
        .frame(width: side, height: side)
    }
}

extension PullRequestGlyph {
    var icon: PullRequestIcon {
        switch self {
        case .gitOpen: .gitOpen
        case .gitDraft: .gitDraft
        case .gitMerged: .gitMerged
        case .gitClosed: .gitClosed
        case .ringApproved: .ringApproved
        case .ringChanges: .ringChanges
        case .ringWaiting: .ringWaiting
        case .comment: .comment
        }
    }
}

extension PullRequestTone {
    /// The colour the design gives the tone. `rowDim` is the colour of the row's look icon (`rowIcon`): a row whose data is stale or inaccessible
    /// draws its marks in it, since it can't be trusted to show a vivid pass or fail.
    func color(rowIcon: NSColor) -> NSColor {
        switch self {
        case .green: AppPalette.gitGreen
        case .red: AppPalette.gitRed
        case .amber: AppPalette.gitAmber
        case .merged: AppPalette.gitMerged
        case .outline: AppPalette.controlBorder
        case .line: AppPalette.line
        case .rowDim: rowIcon
        }
    }
}

extension PullRequestMark {
    /// The icon art and its colour, as the Watcher draws the mark.
    func drawn(rowIcon: NSColor) -> (icon: PullRequestIcon, color: NSColor) {
        (glyph.icon, tone.color(rowIcon: rowIcon))
    }
}

extension PullRequestGitState {
    /// The design's icon and colour for a state (the tracker's badges draw it).
    var icon: (icon: PullRequestIcon, color: NSColor)? {
        mark?.drawn(rowIcon: AppPalette.line)
    }
}
