import Foundation
import MarkdownUI
import QuestmasterCore
import cmark_gfm
import cmark_gfm_extensions

/// A paragraph's inline text as a tree, the part of Markdown a split needs: text, code, breaks, emphasis, strong, strikethrough and links.
/// It is read from cmark with the parser configuration MarkdownUI uses and drawn back through MarkdownUI's own inline types, so a
/// piece of a paragraph looks as the whole did. Offsets are UTF-16 units of `plainText`, the string TextKit measures.
indirect enum DashboardInline: Equatable {
    case text(String)
    case code(String)
    case softBreak
    case lineBreak
    case strong([DashboardInline])
    case emphasis([DashboardInline])
    case strikethrough([DashboardInline])
    case link(URL, [DashboardInline])

    /// What the inline is as plain text: a soft break is the space MarkdownUI sets for it, a line break a newline.
    var plainText: String {
        switch self {
        case .text(let text), .code(let text): text
        case .softBreak: " "
        case .lineBreak: "\n"
        case .strong(let children), .emphasis(let children), .strikethrough(let children), .link(_, let children):
            Self.plainText(of: children)
        }
    }

    static func plainText(of inlines: [DashboardInline]) -> String {
        inlines.map(\.plainText).joined()
    }

    /// The inlines of `inlines` between two offsets of their plain text, as inlines: a leaf cut in two keeps its style on both sides.
    static func slice(_ inlines: [DashboardInline], from start: Int, to end: Int) -> [DashboardInline] {
        guard start < end else {
            return []
        }
        var result: [DashboardInline] = []
        var offset = 0
        for inline in inlines {
            let length = inline.plainText.utf16.count
            defer { offset += length }
            guard offset < end, offset + length > start else {
                continue
            }
            let lower = max(start - offset, 0)
            let upper = min(end - offset, length)
            if lower == 0, upper == length {
                result.append(inline)
                continue
            }
            switch inline {
            case .text(let text): result.append(.text(cut(text, lower, upper)))
            case .code(let text): result.append(.code(cut(text, lower, upper)))
            case .softBreak, .lineBreak: result.append(inline)
            case .strong(let children): result.append(.strong(slice(children, from: lower, to: upper)))
            case .emphasis(let children): result.append(.emphasis(slice(children, from: lower, to: upper)))
            case .strikethrough(let children): result.append(.strikethrough(slice(children, from: lower, to: upper)))
            case .link(let url, let children): result.append(.link(url, slice(children, from: lower, to: upper)))
            }
        }
        return result
    }

    private static func cut(_ text: String, _ lower: Int, _ upper: Int) -> String {
        let utf16 = text.utf16
        let start = utf16.index(utf16.startIndex, offsetBy: lower)
        let end = utf16.index(utf16.startIndex, offsetBy: upper)
        return String(text[start..<end])
    }

    /// The MarkdownUI content that draws the inlines as one paragraph.
    static func content(of inlines: [DashboardInline]) -> MarkdownContent {
        MarkdownContent {
            Paragraph { inlineContent(of: inlines) }
        }
    }

    private static func inlineContent(of inlines: [DashboardInline]) -> InlineContent {
        InlineContentBuilder.buildArray(inlines.map(inlineContent(of:)))
    }

    private static func inlineContent(of inline: DashboardInline) -> InlineContent {
        switch inline {
        case .text(let text): InlineContentBuilder.buildExpression(text)
        case .code(let text): Code(text)._inlineContent
        case .softBreak: SoftBreak()._inlineContent
        case .lineBreak: LineBreak()._inlineContent
        case .strong(let children): Strong { inlineContent(of: children) }._inlineContent
        case .emphasis(let children): Emphasis { inlineContent(of: children) }._inlineContent
        case .strikethrough(let children): Strikethrough { inlineContent(of: children) }._inlineContent
        case .link(let url, let children): InlineLink(destination: url) { inlineContent(of: children) }._inlineContent
        }
    }
}

/// A plain paragraph of an agent's reply: the text the Log can break at a line when it reaches across the figure's top. It holds its
/// inlines and measures itself (`DashboardParagraphMeasure`); one object per paragraph of a text, kept with the text's segments.
final class DashboardChatParagraph {
    let inlines: [DashboardInline]
    private(set) lazy var content: MarkdownContent = DashboardInline.content(of: inlines)
    private(set) lazy var measure = DashboardParagraphMeasure(inlines: inlines)

    init(inlines: [DashboardInline]) {
        self.inlines = inlines
    }
}

/// One piece of an agent's reply the Log lays out on its own: a block drawn by MarkdownUI whole, a plain paragraph that can be cut at a line,
/// or one item of a tight list.
enum DashboardChatBlock {
    case markdown(MarkdownContent)
    case paragraph(DashboardChatParagraph)
}

struct DashboardChatBlockPart {
    let block: DashboardChatBlock
    /// An item after the first of a list split into its items: it follows the item above with no gap, as a tight list does.
    let continuesList: Bool
}

/// An agent's reply as the pieces the Log's layout places (`DashboardLogFloatLayout`): each top-level block, and each item of a tight bullet or
/// numbered list, so a block wholly above the figure's top runs the whole width while one level with it is set in; a plain paragraph is
/// kept as inlines so it can be cut at the line the figure's top falls on. Parsed once per text.
enum DashboardChatSegments {
    private final class Box {
        let parts: [DashboardChatBlockPart]
        init(_ parts: [DashboardChatBlockPart]) { self.parts = parts }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 100
        return cache
    }()

    static func parts(of text: String) -> [DashboardChatBlockPart] {
        let key = text as NSString
        if let box = cache.object(forKey: key) {
            return box.parts
        }
        let box = Box(split(text) ?? [DashboardChatBlockPart(block: .markdown(DashboardChatMarkdownCache.content(for: text)), continuesList: false)])
        cache.setObject(box, forKey: key)
        return box.parts
    }

    /// nil when cmark gives no usable block ranges: the text is then one block.
    private static func split(_ text: String) -> [DashboardChatBlockPart]? {
        guard !text.isEmpty else {
            return []
        }
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else {
            return nil
        }
        defer { cmark_parser_free(parser) }
        // The extensions MarkdownUI turns on, so a block and its inlines are what it would draw.
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let syntaxExtension = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, syntaxExtension)
            }
        }
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let document = cmark_parser_finish(parser) else {
            return nil
        }
        defer { cmark_node_free(document) }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parts: [DashboardChatBlockPart] = []
        var node = cmark_node_first_child(document)
        while let current = node {
            defer { node = cmark_node_next(current) }
            guard let range = lineRange(of: current, lineCount: lines.count) else {
                return nil
            }
            switch typeName(of: current) {
            case "paragraph":
                if let inlines = inlines(of: current) {
                    parts.append(DashboardChatBlockPart(block: .paragraph(DashboardChatParagraph(inlines: inlines)), continuesList: false))
                    continue
                }
            case "list":
                if let items = tightItems(of: current, lines: lines) {
                    parts.append(contentsOf: items)
                    continue
                }
            default:
                break
            }
            parts.append(DashboardChatBlockPart(block: .markdown(MarkdownContent(slice(lines, range))), continuesList: false))
        }
        return parts
    }

    /// A tight bullet or numbered list as one block per item, so the items level with the figure are set in and those above it are not.
    /// Each item is its own source lines, a numbered one starting at its own number. nil for a loose list, a task list, or when an item's lines
    /// cannot be read.
    private static func tightItems(of list: UnsafeMutablePointer<cmark_node>, lines: [String]) -> [DashboardChatBlockPart]? {
        guard cmark_node_get_list_tight(list) != 0 else {
            return nil
        }
        var parts: [DashboardChatBlockPart] = []
        var item = cmark_node_first_child(list)
        while let current = item {
            defer { item = cmark_node_next(current) }
            guard typeName(of: current) == "item", let range = lineRange(of: current, lineCount: lines.count) else {
                return nil
            }
            parts.append(DashboardChatBlockPart(block: .markdown(MarkdownContent(slice(lines, range))), continuesList: !parts.isEmpty))
        }
        return parts.isEmpty ? nil : parts
    }

    private static func lineRange(of node: UnsafeMutablePointer<cmark_node>, lineCount: Int) -> ClosedRange<Int>? {
        let start = Int(cmark_node_get_start_line(node))
        let end = Int(cmark_node_get_end_line(node))
        guard start > 0, end >= start, end <= lineCount else {
            return nil
        }
        return start...end
    }

    private static func slice(_ lines: [String], _ range: ClosedRange<Int>) -> String {
        lines[(range.lowerBound - 1)...(range.upperBound - 1)].joined(separator: "\n")
    }

    private static func typeName(of node: UnsafeMutablePointer<cmark_node>) -> String {
        String(cString: cmark_node_get_type_string(node))
    }

    /// The paragraph's inlines, or nil when it holds one the split cannot draw back (an image, inline HTML or a link MarkdownUI would resolve
    /// differently): such a paragraph stays a block.
    private static func inlines(of paragraph: UnsafeMutablePointer<cmark_node>) -> [DashboardInline]? {
        var result: [DashboardInline] = []
        var child = cmark_node_first_child(paragraph)
        while let current = child {
            defer { child = cmark_node_next(current) }
            guard let inline = inline(of: current) else {
                return nil
            }
            result.append(inline)
        }
        return result.isEmpty ? nil : result
    }

    private static func inline(of node: UnsafeMutablePointer<cmark_node>) -> DashboardInline? {
        func children() -> [DashboardInline]? {
            var result: [DashboardInline] = []
            var child = cmark_node_first_child(node)
            while let current = child {
                guard let inline = inline(of: current) else {
                    return nil
                }
                result.append(inline)
                child = cmark_node_next(current)
            }
            return result
        }
        func literal() -> String {
            cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
        }
        switch typeName(of: node) {
        case "text": return .text(literal())
        case "code": return .code(literal())
        case "softbreak": return .softBreak
        case "linebreak": return .lineBreak
        case "strong": return children().map(DashboardInline.strong)
        case "emph": return children().map(DashboardInline.emphasis)
        case "strikethrough": return children().map(DashboardInline.strikethrough)
        case "link":
            guard let destination = cmark_node_get_url(node).map({ String(cString: $0) }), let url = URL(string: destination),
                  let inner = children()
            else {
                return nil
            }
            return .link(url, inner)
        default:
            return nil
        }
    }
}
