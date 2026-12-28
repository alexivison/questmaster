import Foundation

/// A plan as the box renders it. Rendering must not hide any of what is approved: a plan with anything the renderer would leave out shows as
/// its source, and characters that would not show are named.
public enum DashboardPlanSource {
    /// The plan as Markdown; as its own source in a code block when rendering it would drop a link's address or title, a reference
    /// definition, an image, a fence's words, a table's cells, or turn an entity into a character that does not show. HTML is shown as written.
    public static func markdown(_ plan: String) -> String {
        let source = plan.replacingOccurrences(of: "\r\n", with: "\n")
        return hidesWhenRendered(source) ? DashboardToolInput.block(named(source)) : named(source)
    }

    /// Control and format characters named, but for the joiners and tags an emoji is made of.
    private static func named(_ source: String) -> String {
        let scalars = Array(source.unicodeScalars)
        var shown = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            let category = scalar.properties.generalCategory
            let hides = category == .format || category == .lineSeparator || category == .paragraphSeparator
                || category == .control && scalar != "\n" && scalar != "\t"
            if hides, !joinsEmoji(scalars, at: index) {
                shown.append(contentsOf: DashboardToolInput.name(of: scalar).unicodeScalars)
            } else {
                shown.append(scalar)
            }
        }
        return String(shown)
    }

    /// A zero width joiner between two emoji, or a tag of a flag's: U+1F3F4, a few tags, the closing U+E007F.
    private static func joinsEmoji(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        func isPicture(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0x2000 && scalar.properties.isEmoji }
        let tags: ClosedRange<UInt32> = 0xE0020...0xE007F
        if scalars[index].value == 0x200D {
            let before = scalars[..<index].last { $0.value != 0xFE0F && !$0.properties.isEmojiModifier }
            return before.map(isPicture) == true && index + 1 < scalars.count && isPicture(scalars[index + 1])
        }
        guard tags.contains(scalars[index].value) else {
            return false
        }
        var start = index
        while start > 0, tags.contains(scalars[start - 1].value), scalars[start - 1].value != 0xE007F {
            start -= 1
        }
        var end = start
        while end < scalars.count, tags.contains(scalars[end].value), scalars[end].value != 0xE007F {
            end += 1
        }
        return start > 0 && scalars[start - 1].value == 0x1F3F4 && end < scalars.count && scalars[end].value == 0xE007F && end - start <= 7 && index <= end
    }

    /// Errs towards yes: showing a plan's source loses its formatting, and hiding a line of it loses what was approved.
    private static func hidesWhenRendered(_ source: String) -> Bool {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A line of HTML can swallow a fence, so then every line is read as prose.
        let readsFences = !lines.contains { $0.drop { $0 == " " }.hasPrefix("<") }
        var fence: (mark: Character, count: Int)?
        var tableColumns: Int?
        var previous = ""
        for line in lines {
            let indent = line.prefix { $0 == " " }.count
            if let open = fence {
                let run = line.dropFirst(indent).prefix { $0 == open.mark }.count
                if indent <= 3, run >= open.count, line.dropFirst(indent + run).allSatisfy({ $0 == " " || $0 == "\t" }) {
                    fence = nil
                }
                continue
            }
            // Past the marks of quotes and lists, a fence may carry words that are not drawn.
            let body = line.drop { " \t>-*+.0123456789".contains($0) }
            if let mark = body.first, mark == "`" || mark == "~" {
                let run = body.prefix { $0 == mark }.count
                if run >= 3 {
                    let info = body.dropFirst(run).trimmingCharacters(in: .whitespaces)
                    if info.contains(where: \.isWhitespace) {
                        return true
                    }
                    // Only a fence at the margin is sure to hold every line up to its close: one in a list ends with its item.
                    if readsFences, line.first == mark, mark == "~" || !info.contains("`") {
                        fence = (mark, run)
                        tableColumns = nil
                        previous = ""
                        continue
                    }
                }
            }
            if line.contains("](") || line.contains("]:") || line.range(of: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);", options: .regularExpression) != nil {
                return true
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                tableColumns = nil
            } else if let columns = tableColumns {
                if cells(line) > columns {
                    return true
                }
            } else if line.contains("-"), line.allSatisfy({ " \t|:->".contains($0) }), previous.contains("|") || line.contains("|") {
                tableColumns = cells(previous)
            }
            previous = line
        }
        return false
    }

    /// A table row's cells: the text between its pipes, those escaped aside, with the outer pipes left out.
    private static func cells(_ line: String) -> Int {
        var row = line.drop { " \t>".contains($0) }.replacingOccurrences(of: "\\|", with: "").trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") {
            row.removeFirst()
        }
        if row.hasSuffix("|") {
            row.removeLast()
        }
        return row.split(separator: "|", omittingEmptySubsequences: false).count
    }
}
