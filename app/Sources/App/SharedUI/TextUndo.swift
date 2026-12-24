import AppKit

extension NSTextView {
    /// Puts in text the user didn't type here (a cleared or switched draft, a reloaded file, a picked suggestion) and
    /// forgets the undo history: its steps name ranges of the old text.
    func replaceTextFromOutside(_ text: String) {
        string = text
        forgetUndoHistory()
    }

    func forgetUndoHistory() {
        breakUndoCoalescing()
        undoManager?.removeAllActions()
    }
}
