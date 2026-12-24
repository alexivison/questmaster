import Foundation

/// The short name a model is drawn by: `claude-opus-5-6` is `Opus 5.6`, and `openai-codex/gpt-5.6-sol` is `GPT-5.6 Sol`.
///
/// It is the name the harness or the catalog gave, tidied; with none, it is worked out from the id's shape, never from a list
/// of models, so a new model of any vendor needs no change here. It is for display only: requests carry the id.
public enum ModelDisplayName {
    /// `reported` is the harness's or the catalog's own name for the model, empty when it gave none.
    public static func name(for id: String, reported: String = "") -> String {
        let reported = reported.trimmingCharacters(in: .whitespacesAndNewlines)
        let bareID = id.split(separator: "/").last.map(String.init) ?? id
        // A harness repeats the id of a model it has no name for.
        guard !reported.isEmpty, reported != id, reported != bareID else {
            return derived(from: bareID) ?? id
        }
        return tidied(reported)
    }

    /// `Google: Gemini 3.5 Flash` without its vendor, `Claude Haiku 4.5 (latest)` without the tag and the vendor.
    private static func tidied(_ reported: String) -> String {
        var name = reported
        if let vendor = name.range(of: ": ") {
            name = String(name[vendor.upperBound...])
        }
        if name.hasSuffix(latestTag) {
            name.removeLast(latestTag.count)
        }
        // `Claude 3.5 Sonnet` keeps its vendor: the rest is no name.
        if name.hasPrefix(claudeVendor), name.dropFirst(claudeVendor.count).first?.isLetter == true {
            name.removeFirst(claudeVendor.count)
        }
        return name.isEmpty ? reported : name
    }

    private static let latestTag = " (latest)"
    private static let claudeVendor = "Claude "
    /// Claude Code's mark for the million-token context window.
    private static let longContextSuffix = "[1m]"

    /// The name an id's words spell, or nil for an id that is not plain words and versions between dashes.
    private static func derived(from bareID: String) -> String? {
        var id = bareID
        var context: [String] = []
        if id.hasSuffix(longContextSuffix) {
            id.removeLast(longContextSuffix.count)
            context = ["1M"]
        }
        // A release date: 20251001 or 2025-08-07.
        id = id.replacingOccurrences(of: "-(\\d{8}|\\d{4}-\\d{2}-\\d{2})$", with: "", options: .regularExpression)
        var parts: [String] = []
        for part in id.split(separator: "-", omittingEmptySubsequences: false).map(String.init) {
            guard !part.isEmpty, part.allSatisfy(isPlain) else {
                return nil
            }
            // Ids spell a dotted version with dashes: opus-5-6.
            if isVersionNumber(part), let last = parts.last, last.split(separator: ".").allSatisfy({ isVersionNumber(String($0)) }) {
                parts[parts.count - 1] = "\(last).\(part)"
            } else {
                parts.append(part)
            }
        }
        if parts.count > 1, parts[0] == "claude", parts[1].first.map(isDigit) == false {
            parts.removeFirst()
        }
        if parts.count > 1, parts[0] == "gpt" {
            let isVersioned = parts[1].first.map(isDigit) == true
            parts.replaceSubrange(0...1, with: isVersioned ? ["GPT-\(parts[1])"] : ["GPT", parts[1]])
        }
        return (parts.map(word) + context).joined(separator: " ")
    }

    /// `sol` is `Sol` and `35b` is `35B`.
    private static func word(_ part: String) -> String {
        part.first.map(isDigit) == true ? part.uppercased() : part.prefix(1).uppercased() + part.dropFirst()
    }

    /// `5` or `12`; a date's longer or zero-led runs of digits are none.
    private static func isVersionNumber(_ part: String) -> Bool {
        (1...2).contains(part.count) && part.allSatisfy(isDigit) && (part == "0" || part.first != "0")
    }

    private static func isPlain(_ character: Character) -> Bool {
        ("a"..."z").contains(character) || isDigit(character) || character == "."
    }

    private static func isDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }
}
