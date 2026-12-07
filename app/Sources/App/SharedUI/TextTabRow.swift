import QuestmasterCore
import AppKit
import SwiftUI

/// Geometry of a text tab row (`Tabs (Simple).svg`): JetBrains Mono 12pt, and `Space.item` on each side of the 2 x 2
/// square turned 45° between the tabs. A 12pt line is 16 high, more than `ControlHeight.chip` holds, so the row is
/// `ControlHeight.compact` high with the line centred: its baseline 17 down. Measured from the user's mock (at 10pt),
/// the separator's centre sits 4.8 over the baseline.
enum TextTabMetrics {
    static let height = ControlHeight.compact
    /// Each side of the separator. The user asked for 10 (`Space.item`) in place of the design's 5 (2026-11-17), in every text
    /// tab row: the Worker Log's, the Quest Log's and the Artifacts'.
    static let separatorGap = Space.item
    static let labelBaseline: CGFloat = 17
    /// The separator's 2 x 2 square is 2.83 across once turned, its centre 4.8 over the baseline: the design's 4 at 10pt,
    /// scaled to 12.
    static let svgDiamondDiagonal: CGFloat = 2.83
    static let svgDiamondRaise: CGFloat = 4.8
    static let svgDiamondTop = labelBaseline - svgDiamondRaise - svgDiamondDiagonal / 2
    /// How far a clipped side fades out.
    static let fadeWidth = Space.section
}

/// A row of text tabs with a diamond between each pair. A row wider than its frame scrolls sideways with no scroller,
/// and a side with hidden tabs fades out. The selection scrolls to the middle when it changes, so the selected tab is
/// never left under a fade. The Quest Log and the Artifacts use it.
struct TextTabRow: View {
    let titles: [String]
    /// The selected tab's index in `titles`.
    let selectedIndex: Int
    /// Whether the panel has the keys, which a selected tab's label follows.
    let areaFocused: Bool
    /// The tab under the pointer, for the renders.
    var previewHoveredIndex: Int?
    let onSelect: (Int) -> Void

    var body: some View {
        TabStripScroll(selectedIndex: selectedIndex, height: TextTabMetrics.height) {
            HStack(spacing: 0) {
                ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                    if index > 0 {
                        TextTabSeparator()
                    }
                    TextTab(
                        title: title,
                        selected: index == selectedIndex,
                        areaFocused: areaFocused,
                        previewHovered: index == previewHoveredIndex,
                        onSelect: { onSelect(index) }
                    )
                    .id(index)
                }
            }
        }
    }
}

/// A strip of tabs that scrolls sideways with no scroller when it is wider than its frame, and fades out each side that has tabs hidden
/// past it. Each tab carries `.id(index)`; a change of `selectedIndex` scrolls that tab to the middle, so the selected tab is never left
/// under a fade. The text tabs and the Worker Log's tabs use it. A strip narrower than its frame sits at `alignment`: centred for the
/// other text tabs, leading for the Worker Log, so a joining worker's tab never moves the others.
///
/// A scroll view clips to its bounds, and so does the edge mask over it. `topOverflow` opens the top of both, by that many points, so
/// what a tab draws above the strip (the Worker Log's familiars: effects, a bubble, an entrance) shows over whatever stands above it. Only
/// the top opens: the sides are still cut at the strip's edges (the mask's own width) and fade where tabs are hidden. The scroll view keeps
/// its frame, so the opened part is no part of it and takes no events: a click or a scroll over it reaches what stands under it.
struct TabStripScroll<Content: View>: View {
    let selectedIndex: Int
    let height: CGFloat
    var alignment: Alignment = .center
    /// How far above the strip the content may draw; the strip's own size is unchanged.
    var topOverflow: CGFloat = 0
    @ViewBuilder let content: Content

    @State private var overflow = ScrollOverflow()

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    content
                        .frame(minWidth: viewport.size.width, alignment: alignment)
                        .background(ScrollerHider())
                        .background(ScrollOverflowObserver(axis: .horizontal) { overflow = $0 })
                        .background(ScrollClipOpener(isOpen: topOverflow > 0))
                }
                .scrollIndicators(.hidden)
                .onAppear { proxy.scrollTo(selectedIndex, anchor: .center) }
                .onChange(of: selectedIndex) { proxy.scrollTo(selectedIndex, anchor: .center) }
                .mask { edgeFades }
            }
        }
        .frame(height: height)
    }

    /// Opaque, with a fade at each end that has tabs hidden past it, and `topOverflow` taller than the strip, upward.
    private var edgeFades: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [overflow.before ? .clear : AppPalette.mask.swiftUI, AppPalette.mask.swiftUI], startPoint: .leading, endPoint: .trailing)
                .frame(width: TextTabMetrics.fadeWidth)
            AppPalette.mask.swiftUI
            LinearGradient(colors: [AppPalette.mask.swiftUI, overflow.after ? .clear : AppPalette.mask.swiftUI], startPoint: .leading, endPoint: .trailing)
                .frame(width: TextTabMetrics.fadeWidth)
        }
        .frame(height: height + topOverflow)
        .frame(height: height, alignment: .bottom)
    }
}

/// Stops the enclosing scroll view, its clip view and its document from cutting what draws outside their bounds, so a horizontal strip's
/// content can rise above it. Whatever clips the sides then is the strip's mask. A scroll view keeps the frame it was given, which is all
/// that routes events to it, so the part that draws outside it takes none.
private struct ScrollClipOpener: NSViewRepresentable {
    let isOpen: Bool

    func makeNSView(context: Context) -> ScrollClipOpenerView {
        let view = ScrollClipOpenerView()
        view.isOpen = isOpen
        return view
    }

    func updateNSView(_ view: ScrollClipOpenerView, context: Context) {
        view.isOpen = isOpen
        DispatchQueue.main.async { view.apply() }
    }
}

private final class ScrollClipOpenerView: NSView {
    var isOpen = false
    /// Whether this view ever opened the scroll view: a strip that never needs it keeps the views' own clipping untouched.
    private var hasOpened = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    func apply() {
        guard window != nil, isOpen || hasOpened, let scrollView = enclosingScrollView else {
            return
        }
        hasOpened = hasOpened || isOpen
        scrollView.clipsToBounds = !isOpen
        scrollView.contentView.clipsToBounds = !isOpen
        scrollView.documentView?.clipsToBounds = !isOpen
    }
}

/// One tab: its label in a `TextTabLook`, centred on the row's baseline. A click selects it. A tab given a `width` wider than its label
/// centres the label in it (the Worker Log's tab with a familiar over it) and takes clicks across the whole width.
struct TextTab: View {
    let title: String
    let selected: Bool
    let areaFocused: Bool
    let previewHovered: Bool
    var width: CGFloat?
    let onSelect: () -> Void

    @State private var pointerOver = false

    var body: some View {
        let look = TextTabLook.tab(selected: selected, areaFocused: areaFocused, underPointer: pointerOver || previewHovered)
        BaselineText(title, font: look.bold ? AppFonts.workerTabSelected : AppFonts.workerTab, color: look.label.color, baseline: TextTabMetrics.labelBaseline)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: width, height: TextTabMetrics.height)
            .contentShape(Rectangle())
            .onHover { pointerOver = $0 }
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(selected ? "Selected" : "")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The diamond between two tabs: the design's #444C56, now the `line` colour #474F59.
struct TextTabSeparator: View {
    var body: some View {
        Color.clear
            .frame(width: TextTabMetrics.svgDiamondDiagonal, height: TextTabMetrics.height)
            .overlay(alignment: .top) {
                DiamondShape()
                    .fill(AppPalette.line.swiftUI)
                    .frame(width: TextTabMetrics.svgDiamondDiagonal, height: TextTabMetrics.svgDiamondDiagonal)
                    .padding(.top, TextTabMetrics.svgDiamondTop)
            }
            .padding(.horizontal, TextTabMetrics.separatorGap)
            .accessibilityHidden(true)
    }
}
