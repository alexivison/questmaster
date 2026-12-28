import Foundation

/// A permission prompt's tool input as the box shows it, in Markdown code blocks. What is approved must all be there: nothing is cut or
/// rewritten beyond decoding a `command`, and characters that would not show are named.
public enum DashboardToolInput {
    /// A string `command` decoded in its own block, with real line breaks, and the other members under it as they are written. Anything
    /// else is shown as it is.
    public static func markdown(_ input: String) -> String {
        guard let call = commandAndOthers(input) else {
            return block(input)
        }
        guard !call.others.isEmpty else {
            return block(call.command)
        }
        return block(call.command) + "\n\n" + block("{\n" + call.others.joined(separator: ",\n") + "\n}")
    }

    /// `text` with each control and format character but the line break and the tab named as `⟨U+202E⟩`: those hide or reorder what is read.
    public static func visible(_ text: String) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator:
                shown.append(contentsOf: String(format: "⟨U+%04X⟩", scalar.value).unicodeScalars)
            default:
                shown.append(scalar)
            }
        }
        return String(shown)
    }

    /// The decoded command and the other members' own lines, or nil where they cannot be told apart for certain: the input is no object with
    /// a string `command`, or its members are not one to a line two spaces in, as the daemon indents them, or a name comes twice.
    private static func commandAndOthers(_ input: String) -> (command: String, others: [String])? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
              let command = object["command"] as? String else {
            return nil
        }
        let lines = input.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "{", lines.last == "}" else {
            return nil
        }
        var members: [String] = []
        for line in lines.dropFirst().dropLast() {
            if line.hasPrefix("  \"") {
                members.append(line)
            } else if members.isEmpty {
                return nil
            } else {
                members[members.count - 1] += "\n" + line
            }
        }
        let others = members.filter { !$0.hasPrefix("  \"command\":") }.map { $0.hasSuffix(",") ? String($0.dropLast()) : $0 }
        guard members.count == object.count, others.count == members.count - 1 else {
            return nil
        }
        return (command, others)
    }

    /// A fence longer than any run of backticks inside, so the text cannot close its own block.
    private static func block(_ text: String) -> String {
        var longest = 0
        var run = 0
        for scalar in text.unicodeScalars {
            run = scalar == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\n\(visible(text))\n\(fence)"
    }
}
