import AppKit
import QuestmasterCore

/// How many lines a worker's feed entry takes in the Battle Report's log column, wrapped at the column's width: what the row's text needs
/// before `DashboardModel.workerTextLines` shares its line budget. Laid out with TextKit at the entry's own fonts, as SwiftUI's `Text` sets them.
enum DashboardLineMeasure {
    /// What a count depends on: the text with the font each part is set in, and the width. A row's body asks again for every line it
    /// shows, so a held count saves a TextKit layout each time.
    private struct Key: Hashable {
        struct Part: Hashable {
            let text: String
            let font: NSFont
        }
        let parts: [Part]
        let width: CGFloat
    }

    /// Up to `cacheLimit` counts; the table starts over on reaching it. A page holds a few dozen lines at one width, so only a long
    /// resize drag, which asks at a new width each frame, ever fills it.
    static let cacheLimit = 2000
    private static let cache = BoundedCache<Key, Int>(limit: cacheLimit)

    /// The lines `line`'s text takes in `width` points (the text's own width, the time column taken off), at least one.
    static func lineCount(of line: WorkerChatLine, width: CGFloat, style: WorkerChatLineStyle = .dashboard) -> Int {
        guard width > 0 else {
            return 1
        }
        let key = Key(
            parts: line.segments.map { Key.Part(text: $0.text, font: WorkerChatMetrics.font(for: $0.style, chat: style.chatFont, name: style.nameFont)) },
            width: width
        )
        return cache.value(for: key) { layoutCount(of: line, width: width, style: style) }
    }

    private static func layoutCount(of line: WorkerChatLine, width: CGFloat, style: WorkerChatLineStyle) -> Int {
        let text = NSMutableAttributedString()
        for segment in line.segments {
            let font = WorkerChatMetrics.font(for: segment.style, chat: style.chatFont, name: style.nameFont)
            text.append(NSAttributedString(string: segment.text, attributes: [.font: font]))
        }
        let storage = NSTextStorage(attributedString: text)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var count = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in
            count += 1
        }
        return max(count, 1)
    }
}
