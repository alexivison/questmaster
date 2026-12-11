import AppKit
import MarkdownUI
import QuestmasterCore
import SwiftUI

/// Where a plain paragraph of an agent's reply breaks into lines, measured with TextKit at the fonts and line spacing the chat's Markdown theme
/// sets (`DashboardChatDesign`), so the Log can run the lines above the figure's top across the whole width and set the rest in beside it
/// (`DashboardLogFloat`). One object per paragraph, main thread only (the layout asks it); it keeps the line breaks it found for the widths it
/// was asked at, which are the Log's (a resize drag asks at a new one each frame, so the table starts over at `tableLimit`).
final class DashboardParagraphMeasure {
    /// The line breaks of the paragraph at two widths: the whole width, and the width set in beside the figure.
    struct Table {
        /// The paragraph's lines at the whole width, as ranges of its plain text.
        let lines: [NSRange]
        /// `tails[k]` is how many lines the text after the first `k` full-width lines takes set in; `tails[0]` is the whole paragraph set in.
        let tails: [Int]

        func height(head: Int) -> CGFloat {
            Metrics.height(lines: head + tails[head])
        }
    }

    private struct TableKey: Hashable {
        let width: CGFloat
        let narrow: CGFloat
    }

    private let plain: NSAttributedString
    private let inlines: [DashboardInline]
    private let inset: CGFloat
    private var tables: [TableKey: Table] = [:]
    private var wholes: [CGFloat: CGFloat] = [:]
    static let tableLimit = 12

    /// `inset` is the paragraph's room either side inside its view (the chat's text inset): the lines break at the view's width less both.
    init(inlines: [DashboardInline], inset: CGFloat = DashboardLayout.chatTextInset) {
        self.inlines = inlines
        self.inset = inset
        plain = Self.attributed(inlines)
    }

    /// The paragraph's height drawn whole in a view `width` wide.
    func height(width: CGFloat) -> CGFloat {
        let textWidth = max(width - 2 * inset, 1)
        if let held = wholes[textWidth] {
            return held
        }
        let whole = Self.layout(plain, width: textWidth)
        let result = Metrics.height(lines: whole.lines.count)
        if wholes.count >= Self.tableLimit {
            wholes.removeAll()
        }
        wholes[textWidth] = result
        return result
    }

    /// How the paragraph is cut when the figure's top stands `depth` above its bottom edge: the lines of its end that lie level with the
    /// figure are set in (a view `narrow` wide, in a Log `width` wide), the ones above run `width`. The height it then takes, and how many
    /// lines run the whole width.
    func straddle(width: CGFloat, narrow: CGFloat, depth: CGFloat) -> (headLines: Int, height: CGFloat) {
        let table = table(width: width, narrow: narrow)
        let level = DashboardLogFloat.levelLines(depth: Double(depth), pitch: Double(Metrics.step))
        let head = DashboardLogFloat.headLines(level: level, fullLines: table.lines.count) { table.tails[$0] }
        return (head, table.height(head: head))
    }

    /// The pieces to draw for a paragraph that straddled and was given `height`: the first lines at the whole width and the rest to be set in.
    /// The head count is the fewest full-width lines that make that height, as `straddle`'s answer or an earlier one that is as tall and sets
    /// in at least as many lines, so the view needs no more than the height it was given to find it. `head` is nil when none run the whole width.
    func pieces(width: CGFloat, narrow: CGFloat, height: CGFloat) -> (head: MarkdownContent?, tail: MarkdownContent, headHeight: CGFloat) {
        let table = table(width: width, narrow: narrow)
        let head = (0..<max(table.lines.count, 1)).first { abs(table.height(head: $0) - height) < 0.5 } ?? 0
        let text = DashboardInline.plainText(of: inlines) as NSString
        guard head > 0, head < table.lines.count else {
            return (nil, DashboardInline.content(of: inlines), 0)
        }
        var headEnd = NSMaxRange(table.lines[head - 1])
        while headEnd > 0, let scalar = Unicode.Scalar(text.character(at: headEnd - 1)), CharacterSet.whitespacesAndNewlines.contains(scalar) {
            headEnd -= 1
        }
        let tailStart = table.lines[head].location
        return (
            DashboardInline.content(of: DashboardInline.slice(inlines, from: 0, to: headEnd)),
            DashboardInline.content(of: DashboardInline.slice(inlines, from: tailStart, to: text.length)),
            CGFloat(head) * Metrics.step
        )
    }

    private func table(width: CGFloat, narrow: CGFloat) -> Table {
        let key = TableKey(width: width, narrow: narrow)
        if let held = tables[key] {
            return held
        }
        let full = Self.layout(plain, width: max(width - 2 * inset, 1))
        let narrowWidth = max(narrow - 2 * inset, 1)
        var tails = [Self.layout(plain, width: narrowWidth).lines.count]
        for line in full.lines.dropFirst() {
            let rest = plain.attributedSubstring(from: NSRange(location: line.location, length: plain.length - line.location))
            tails.append(Self.layout(rest, width: narrowWidth).lines.count)
        }
        let table = Table(lines: full.lines, tails: tails)
        if tables.count >= Self.tableLimit {
            tables.removeAll()
        }
        tables[key] = table
        return table
    }

    /// How tall SwiftUI draws the chat's paragraph: the first line, and each line after it by `step` (the line's height rounded as `Text` rounds it,
    /// and the theme's spacing). TextKit finds where the lines break but rounds heights its own way, so the heights are read from SwiftUI itself, once,
    /// by drawing one paragraph of one line and one of five.
    enum Metrics {
        static let first: CGFloat = measured.first
        static let step: CGFloat = measured.step

        static func height(lines: Int) -> CGFloat {
            lines > 0 ? first + CGFloat(lines - 1) * step : 0
        }

        private static let measured: (first: CGFloat, step: CGFloat) = {
            func drawn(_ lines: Int) -> CGFloat {
                let inlines = (0..<lines).flatMap { [DashboardInline.text("x")] + ($0 < lines - 1 ? [.lineBreak] : []) }
                let view = DashboardChatMarkdown(content: DashboardInline.content(of: inlines), role: .agent)
                    .frame(width: 100)
                    .fixedSize(horizontal: false, vertical: true)
                return NSHostingView(rootView: view).fittingSize.height
            }
            let one = drawn(1)
            return (one, (drawn(5) - one) / 4)
        }()
    }

    // MARK: TextKit

    /// The chat Markdown's text: its size, the bold of strong text, the italic of emphasis, and the theme's line spacing, as SwiftUI's `Text` sets
    /// them. Code, links and strikethrough change no metric of a monospaced face, so they carry none here.
    private static func attributed(_ inlines: [DashboardInline]) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = DashboardChatDesign.lineSpacingPoints
        style.lineBreakMode = .byWordWrapping
        let result = NSMutableAttributedString()
        func append(_ inlines: [DashboardInline], bold: Bool, italic: Bool) {
            for inline in inlines {
                switch inline {
                case .text, .code, .softBreak, .lineBreak:
                    let font = AppFonts.monospaced(size: DashboardChatDesign.textSize, weight: bold ? .bold : .regular, italic: italic)
                    result.append(NSAttributedString(string: inline.plainText, attributes: [.font: font, .paragraphStyle: style]))
                case .strong(let children): append(children, bold: true, italic: italic)
                case .emphasis(let children): append(children, bold: bold, italic: true)
                case .strikethrough(let children), .link(_, let children): append(children, bold: bold, italic: italic)
                }
            }
        }
        append(inlines, bold: false, italic: false)
        return result
    }

    /// The line breaks of `text` in `width`: each line's range of the text.
    private static func layout(_ text: NSAttributedString, width: CGFloat) -> (lines: [NSRange], pitch: CGFloat) {
        let storage = NSTextStorage(attributedString: text)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var lines: [NSRange] = []
        var pitch: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            lines.append(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            if pitch == 0 {
                pitch = rect.height
            }
        }
        return (lines, pitch)
    }
}
