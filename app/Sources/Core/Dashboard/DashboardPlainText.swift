import Foundation

/// A master's message as plain text for the Dashboard: markdown syntax dropped, the words kept, and the paragraphs, list
/// items and lines run together into one flow, which the row clamps to its line limit. Only the syntax a chat message
/// uses is handled (fences, headings, quotes, list markers, emphasis, inline code, links, images, strikethrough and HTML
/// tags); text that is not markdown passes through, snake_case and a lone `*` included.
public enum DashboardPlainText {
    public static func strip(_ markdown: String) -> String {
        paragraphs(markdown).joined(separator: " ")
    }

    /// The same plain text kept as paragraphs: a blank line in the source ends one, and each is one flowing line of words with no
    /// space before or after it. The detail pane draws these with a gap between them.
    public static func paragraphs(_ markdown: String) -> [String] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var paragraphs: [[String]] = [[]]
        var inFence = false
        func append(_ text: String) {
            let words = text.trimmingCharacters(in: .whitespaces)
            if !words.isEmpty {
                paragraphs[paragraphs.count - 1].append(words)
            }
        }
        for rawLine in lines {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if trimmed.isEmpty {
                if !paragraphs[paragraphs.count - 1].isEmpty {
                    paragraphs.append([])
                }
                continue
            }
            if inFence {
                append(trimmed)
            } else if !isRule(trimmed), !isTableDivider(trimmed) {
                append(inline(blockMarkerRemoved(trimmed)))
            }
        }
        return paragraphs
            .filter { !$0.isEmpty }
            .map { replace(spaceRun, in: $0.joined(separator: " "), with: " ") }
    }

    private static func blockMarkerRemoved(_ line: String) -> String {
        var text = line
        for expression in [headingMarker, quoteMarker, listMarker] {
            text = replace(expression, in: text, with: "")
        }
        return text
    }

    private static func inline(_ line: String) -> String {
        var text = line
        for (expression, template) in inlineRules {
            text = replace(expression, in: text, with: template)
        }
        return text
    }

    private static func isRule(_ line: String) -> Bool {
        guard line.count >= 3 else { return false }
        let characters = Set(line.filter { !$0.isWhitespace })
        return characters.count == 1 && ["-", "*", "_"].contains(characters.first!)
    }

    private static func isTableDivider(_ line: String) -> Bool {
        line.contains("-") && line.allSatisfy { "|-: ".contains($0) }
    }

    private static func replace(_ expression: NSRegularExpression, in text: String, with template: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are literals below, checked by the tests.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let spaceRun = regex(#" {2,}"#)
    private static let headingMarker = regex(#"^#{1,6}\s+"#)
    private static let quoteMarker = regex(#"^(?:>\s?)+"#)
    private static let listMarker = regex(#"^(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?"#)

    /// Applied in order: images before links, code before emphasis, bold before italic.
    private static let inlineRules: [(NSRegularExpression, String)] = [
        (regex(#"!\[([^\]]*)\]\([^)]*\)"#), "$1"),
        (regex(#"\[([^\]]+)\]\([^)]*\)"#), "$1"),
        (regex(#"`+([^`]+)`+"#), "$1"),
        (regex(#"\*\*([^*]+)\*\*"#), "$1"),
        (regex(#"(?<!\w)__([^_]+)__(?!\w)"#), "$1"),
        (regex(#"(?<![*\w])\*([^*\s][^*]*)\*(?![*\w])"#), "$1"),
        (regex(#"(?<![_\w])_([^_\s][^_]*)_(?![_\w])"#), "$1"),
        (regex(#"~~([^~]+)~~"#), "$1"),
        (regex(#"</?[A-Za-z][^>]*>"#), ""),
    ]
}
