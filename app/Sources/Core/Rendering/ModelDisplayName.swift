import Foundation

/// The short name a model id is drawn as beside its agent's logo: `claude-opus-5-6` is `Opus 5.6`, and
/// `openai-codex/gpt-5.6-sol` is `GPT-5.6 Sol`.
///
/// The name comes from the id's shape, never from a list of models, so a new release needs no change here. An id of
/// another shape is drawn as it is. It is for display only: requests carry the id.
public enum ModelDisplayName {
    public static func name(for id: String) -> String {
        var name = id.split(separator: "/").last.map(String.init) ?? id
        var context: [String] = []
        if name.hasSuffix(longContextSuffix) {
            name.removeLast(longContextSuffix.count)
            context = ["1M"]
        }
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let words: [String]?
        switch parts[0] {
        case "claude" where parts.count > 1:
            words = claudeWords(Array(parts.dropFirst()))
        case "gpt" where parts.count > 1:
            words = gptWords(Array(parts.dropFirst()))
        default:
            // An alias, such as `opus`.
            words = parts.count == 1 && isWord(name) ? [name.capitalized] : nil
        }
        return words.map { ($0 + context).joined(separator: " ") } ?? id
    }

    /// Claude Code's mark for the million-token context window.
    private static let longContextSuffix = "[1m]"

    /// `opus-5-6`, with an optional release date after the version.
    private static func claudeWords(_ parts: [String]) -> [String]? {
        guard isWord(parts[0]) else {
            return nil
        }
        let version = parts.dropFirst().prefix(while: isVersion)
        var rest = parts.dropFirst(1 + version.count)
        if let date = rest.first, date.count == 8, date.allSatisfy(isDigit) {
            rest = rest.dropFirst()
        }
        guard !version.isEmpty, rest.allSatisfy(isWord) else {
            return nil
        }
        return [parts[0].capitalized, version.joined(separator: ".")] + rest.map(\.capitalized)
    }

    /// `5.6-sol`.
    private static func gptWords(_ parts: [String]) -> [String]? {
        let version = parts.prefix(while: isVersion)
        let rest = parts.dropFirst(version.count)
        guard !version.isEmpty, rest.allSatisfy(isWord) else {
            return nil
        }
        return ["GPT-" + version.joined(separator: ".")] + rest.map(\.capitalized)
    }

    /// `5`, `12` or `5.6`; a date's longer runs of digits are none.
    private static func isVersion(_ part: String) -> Bool {
        part.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { (1...2).contains($0.count) && $0.allSatisfy(isDigit) }
    }

    private static func isWord(_ part: String) -> Bool {
        !part.isEmpty && part.allSatisfy { ("a"..."z").contains($0) }
    }

    private static func isDigit(_ character: Character) -> Bool {
        ("0"..."9").contains(character)
    }
}
