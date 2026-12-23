import Foundation

/// The home folder as `~` in a feed line's text, so `/Users/name/x` reads `~/x`. Only a home path that starts a path and ends
/// at a path boundary is replaced: `/Users/namesake` and `/opt/Users/name` keep their text. Display only; the records keep
/// the text the backend sent.
public enum WorkerChatHomePath {
    public static func abbreviate(_ text: String, home: String) -> String {
        guard let first = home.first, holds(home, in: text) else {
            return text
        }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == first,
               startsPath(at: index, in: text),
               let end = end(of: home, at: index, in: text),
               endsPath(at: end, in: text) {
                result.append("~")
                index = end
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }

    /// Whether `home` occurs in `text` at all. The feed asks for every line it holds each time an entry arrives, so plain
    /// ASCII (most lines, and most home folders) is answered by a byte search; other text takes the full comparison,
    /// since different bytes can spell the same characters.
    private static func holds(_ home: String, in text: String) -> Bool {
        var home = home
        var text = text
        let found: Bool? = text.withUTF8 { haystack in
            home.withUTF8 { needle -> Bool? in
                guard haystack.allSatisfy({ $0 < 0x80 }), needle.allSatisfy({ $0 < 0x80 }) else {
                    return nil
                }
                return contains(needle, in: haystack)
            }
        }
        return found ?? text.contains(home)
    }

    /// Whether `needle` occurs in `haystack`. `memmem` is not in Linux's Foundation. The search looks for the needle's second byte, not its
    /// first: a home path starts with `/`, which a line full of paths holds far more often than the letter after it.
    private static func contains(_ needle: UnsafeBufferPointer<UInt8>, in haystack: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let needleStart = needle.baseAddress, let haystackStart = haystack.baseAddress, haystack.count >= needle.count else {
            return needle.isEmpty
        }
        let anchor = min(1, needle.count - 1)
        var next = haystackStart + anchor
        let end = haystackStart + (haystack.count - needle.count + anchor + 1)
        while next < end, let match = memchr(next, Int32(needleStart[anchor]), end - next) {
            let found = UnsafePointer(match.assumingMemoryBound(to: UInt8.self))
            if memcmp(found - anchor, needleStart, needle.count) == 0 {
                return true
            }
            next = found + 1
        }
        return false
    }

    /// The index just past `home` when it occurs at `index`.
    private static func end(of home: String, at index: String.Index, in text: String) -> String.Index? {
        guard let end = text.index(index, offsetBy: home.count, limitedBy: text.endIndex),
              text[index..<end] == home else {
            return nil
        }
        return end
    }

    /// Whether a path can start at `index`: nothing that continues a path comes before it.
    private static func startsPath(at index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else {
            return true
        }
        return !isPathCharacter(text[text.index(before: index)])
    }

    /// Whether a path ends at `index`: the text ends, or the next character can't continue a name. A dot continues a name
    /// only when a name character follows it, so `name.` at the end of a sentence is the home folder.
    private static func endsPath(at index: String.Index, in text: String) -> Bool {
        guard index < text.endIndex else {
            return true
        }
        let next = text[index]
        if next == "." {
            let after = text.index(after: index)
            return after == text.endIndex || !isNameCharacter(text[after])
        }
        return !isNameCharacter(next)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-"
    }

    private static func isPathCharacter(_ character: Character) -> Bool {
        isNameCharacter(character) || character == "." || character == "/" || character == "~"
    }
}
