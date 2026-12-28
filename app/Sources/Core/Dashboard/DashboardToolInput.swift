import Foundation

/// A permission prompt's tool input as the box shows it, in Markdown code blocks. What is approved must all be there: nothing is cut or
/// rewritten beyond decoding a `command`, and characters that would not show are named.
public enum DashboardToolInput {
    /// A string `command` decoded in its own block, with real line breaks, and the other members under it as they are written. Anything
    /// else is shown as it is.
    public static func markdown(_ input: String) -> String {
        guard let call = commandAndOthers(input) else {
            return block(visible(input))
        }
        guard !call.others.isEmpty else {
            return block(visible(call.command))
        }
        return block(visible(call.command)) + "\n\n" + block(visible("{\n" + call.others.joined(separator: ",\n") + "\n}"))
    }

    /// `text` with every character that would not show, or would look like a plain space, named as `⟨U+202E⟩`: control characters but the
    /// line break and the tab, those that draw nothing (formats, fillers, joiners, variation selectors), line separators, spaces other than
    /// U+0020 and the blank braille cell.
    public static func visible(_ text: String) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if hides(scalar) {
                shown.append(contentsOf: name(of: scalar).unicodeScalars)
            } else {
                shown.append(scalar)
            }
        }
        return String(shown)
    }

    static func name(of scalar: Unicode.Scalar) -> String {
        String(format: "⟨U+%04X⟩", scalar.value)
    }

    private static func hides(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == " " || scalar == "\n" || scalar == "\t" {
            return false
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator: return true
        default: return scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800
        }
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
    static func block(_ text: String) -> String {
        var longest = 0
        var run = 0
        for scalar in text.unicodeScalars {
            run = scalar == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\n\(text)\n\(fence)"
    }
}
