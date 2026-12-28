import Foundation

/// A stretch of a plan as the box draws it: whole lines of one style, each with its line break.
public struct DashboardPlanRun: Equatable, Sendable {
    public enum Style: Sendable {
        case body, heading, code
    }

    public let style: Style
    public let text: String
}

/// A plan as the box draws it: its own source, styled line by line. Nothing is rendered, so no character of what is approved is left out,
/// and one that would not show is named.
public enum DashboardPlanSource {
    public static func runs(_ plan: String) -> [DashboardPlanRun] {
        let lines = named(plan.replacingOccurrences(of: "\r\n", with: "\n")).components(separatedBy: "\n")
        var runs: [DashboardPlanRun] = []
        var fence: (mark: Character, count: Int)?
        for (index, line) in lines.enumerated() {
            let style = style(of: line, fence: &fence)
            let text = index < lines.count - 1 ? line + "\n" : line
            if runs.last?.style == style {
                runs[runs.count - 1] = DashboardPlanRun(style: style, text: runs[runs.count - 1].text + text)
            } else {
                runs.append(DashboardPlanRun(style: style, text: text))
            }
        }
        return runs
    }

    /// Fenced lines are code, a `#` line is a heading, the rest is body text. An indented line is no code by itself: it is mostly a nested
    /// list item.
    private static func style(of line: String, fence: inout (mark: Character, count: Int)?) -> DashboardPlanRun.Style {
        let body = line.drop { $0 == " " }
        if let open = fence {
            if body.prefix(while: { $0 == open.mark }).count >= open.count, body.allSatisfy({ $0 == open.mark || $0 == " " || $0 == "\t" }) {
                fence = nil
            }
            return .code
        }
        if let mark = body.first, mark == "`" || mark == "~" {
            let count = body.prefix { $0 == mark }.count
            if count >= 3, mark == "~" || !body.dropFirst(count).contains("`") {
                fence = (mark, count)
                return .code
            }
        }
        let marks = body.prefix { $0 == "#" }.count
        let after = body.dropFirst(marks).first
        return (1...6).contains(marks) && (after == nil || after == " " || after == "\t") ? .heading : .body
    }

    /// Characters that would not show named as in a tool call, but for the ones an emoji is made of and the ideographic space, which is
    /// ordinary Japanese text and shows as a space.
    private static func named(_ source: String) -> String {
        let scalars = Array(source.unicodeScalars)
        var shown = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if DashboardToolInput.hides(scalar), scalar.value != 0x3000, !joinsEmoji(scalars, at: index) {
                shown.append(contentsOf: DashboardToolInput.name(of: scalar).unicodeScalars)
            } else {
                shown.append(scalar)
            }
        }
        return String(shown)
    }

    /// A variation selector after an emoji, a zero width joiner between two, or a tag of a flag's: U+1F3F4, a few tags, the closing U+E007F.
    private static func joinsEmoji(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        func isPicture(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0x2000 && scalar.properties.isEmoji }
        let tags: ClosedRange<UInt32> = 0xE0020...0xE007F
        let value = scalars[index].value
        if value == 0xFE0E || value == 0xFE0F {
            guard index > 0 else {
                return false
            }
            let base = scalars[index - 1]
            // A digit, `#` or `*` is an emoji only in a keycap; © and ® are emoji below the rest.
            let isKeycap = index + 1 < scalars.count && scalars[index + 1].value == 0x20E3
            return base.properties.isEmoji && (isPicture(base) || isKeycap || base.value == 0xA9 || base.value == 0xAE)
        }
        if value == 0x200D {
            let before = scalars[..<index].last { $0.value != 0xFE0F && !$0.properties.isEmojiModifier }
            return before.map(isPicture) == true && index + 1 < scalars.count && isPicture(scalars[index + 1])
        }
        guard tags.contains(value) else {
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
}
