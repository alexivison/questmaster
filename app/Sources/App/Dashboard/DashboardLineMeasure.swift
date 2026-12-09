import AppKit
import QuestmasterCore

/// How many lines a worker's feed entry takes in the Battle Report's log column, wrapped at the column's width: what the row's text needs
/// before `DashboardModel.workerTextLines` shares its line budget. Laid out with TextKit at the entry's own fonts, as SwiftUI's `Text` sets them.
enum DashboardLineMeasure {
    /// The lines `line`'s text takes in `width` points (the text's own width, the time column taken off), at least one.
    static func lineCount(of line: WorkerChatLine, width: CGFloat, style: WorkerChatLineStyle = .dashboard) -> Int {
        guard width > 0 else {
            return 1
        }
        let text = NSMutableAttributedString()
        for segment in line.segments {
            let font = segment.style == .name ? style.nameFont : style.chatFont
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
