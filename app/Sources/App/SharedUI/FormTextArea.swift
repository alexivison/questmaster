import AppKit
import SwiftUI

enum FormTextAreaMetrics {
    /// The text starts this far in from the box, as a one-line field's does.
    static let inset = NSSize(width: FormFieldMetrics.textInset, height: Space.item)
    static let font = AppFonts.questLogBody
}

/// A multi-line text field in the same box as `FormTextField`: window fill, a 1pt border in the field's state look, 12pt text
/// inset like a control's. The text scrolls inside the box. Every key goes to the text, line breaks included; the page that owns
/// the field routes the keys that leave it before they get here (`SheetKeyEventMonitor`).
struct FormTextArea: View {
    @Binding var text: String
    var placeholder: String = ""
    /// A change focuses the field.
    let focusNonce: Int
    /// Draws the focused border: the page's keys are on this field.
    let focused: Bool
    /// The field takes the keyboard as it appears: its owner gave it the keys before it was on screen.
    var focusesOnAppear = false
    var isEditable = true
    /// The field takes no input for now (a send in flight): the shared disabled look, no typing. It keeps the keyboard if it has it, so the
    /// keys the owner routes (Esc) still arrive and typing resumes the moment it is enabled again.
    var isDisabled = false
    /// The text can't be saved: the border is the deleted red.
    var invalid = false
    /// The field gained or lost the keyboard, as a click or the page's keys do.
    var onFocusChanged: (Bool) -> Void = { _ in }
    /// A key the field's owner takes before the text does (a send field's Return and Esc): true means it was taken. Not asked while the
    /// text holds marked text (an input method mid-composition), so Return confirms the composition.
    var onKeyDown: ((NSEvent) -> Bool)?
    /// A transparent strip along the bottom of the box, inside its border: the text ends above it, so nothing typed or scrolled runs
    /// under what the owner lays over it (a send field's button). The strip has no fill and no divider.
    var toolbarHeight: CGFloat = 0
    /// The text area starts this far in from the box's left edge, beyond the text's own inset: what the owner lays over the box's left (a send
    /// field's figure) stands in it. The box's chrome still spans the whole width.
    var leadingInset: CGFloat = 0
    /// What the text belongs to, when one field serves several (each session's draft): a change forgets the undo history, even when the
    /// two texts are equal.
    var undoScope: String = ""

    var body: some View {
        VStack(spacing: 0) {
            FormTextAreaRepresentable(
                text: $text,
                placeholder: placeholder,
                focusNonce: focusNonce,
                focusesOnAppear: focusesOnAppear,
                isEditable: isEditable && !isDisabled,
                isDisabled: isDisabled,
                undoScope: undoScope,
                onFocusChanged: onFocusChanged,
                onKeyDown: onKeyDown
            )
            .padding(.leading, leadingInset)
            if toolbarHeight > 0 {
                Color.clear.frame(height: toolbarHeight)
            }
        }
        .fieldChrome(focused: focused, invalid: invalid, disabled: isDisabled)
    }
}

private struct FormTextAreaRepresentable: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusNonce: Int
    let focusesOnAppear: Bool
    let isEditable: Bool
    let isDisabled: Bool
    let undoScope: String
    let onFocusChanged: (Bool) -> Void
    let onKeyDown: ((NSEvent) -> Bool)?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, undoScope: undoScope, onFocusChanged: onFocusChanged)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = FormTextAreaScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        let textView = FormTextAreaTextView()
        textView.delegate = context.coordinator
        textView.onKeyDown = onKeyDown
        textView.onFirstResponderChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.focusChanged(focused)
        }
        textView.isRichText = false
        textView.allowsUndo = true
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = FormTextAreaMetrics.font
        textView.textColor = AppPalette.textBody
        textView.drawsBackground = false
        textView.insertionPointColor = AppPalette.accent
        textView.textContainerInset = FormTextAreaMetrics.inset
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let scrollView = scrollView as! FormTextAreaScrollView
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.onFocusChanged = onFocusChanged
        guard let textView = scrollView.documentView as? FormTextAreaTextView else {
            return
        }
        textView.placeholder = placeholder
        textView.isEditable = isEditable
        textView.textColor = (isDisabled ? AppPalette.textMeta : AppPalette.textBody)
        textView.onKeyDown = onKeyDown
        textView.insertionPointColor = AppPalette.accent
        if textView.string != text {
            textView.replaceTextFromOutside(text)
            // New text from outside (another session's draft, a clear) reads from its start, not from wherever the last text was scrolled.
            scrollView.readsFromStart = true
        }
        if coordinator.undoScope != undoScope {
            coordinator.undoScope = undoScope
            textView.forgetUndoHistory()
        }
        guard coordinator.consumeFocusNonce(focusNonce, onAppear: focusesOnAppear) else {
            return
        }
        let allowsFocus = context.environment.modalAllowsFocus
        DispatchQueue.main.async { [weak textView] in
            guard allowsFocus(), let textView, let window = textView.window else {
                return
            }
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            // The caret's line is wholly in view, with the text container's inset under it.
            scrollView.readsFromStart = false
            textView.scrollToEndOfDocument(nil)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onFocusChanged: (Bool) -> Void
        var undoScope: String
        private var lastFocusNonce: Int?
        /// The field's own history: the window's would mix the edits of every field in it.
        private let undoManager = UndoManager()

        init(text: Binding<String>, undoScope: String, onFocusChanged: @escaping (Bool) -> Void) {
            self.text = text
            self.undoScope = undoScope
            self.onFocusChanged = onFocusChanged
        }

        /// The first value is the field's starting state, not a request, unless the field appears with the keys (`onAppear`); a later one is.
        func consumeFocusNonce(_ nonce: Int, onAppear: Bool) -> Bool {
            defer { lastFocusNonce = nonce }
            guard let lastFocusNonce else {
                return onAppear
            }
            return lastFocusNonce != nonce
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            (textView.enclosingScrollView as? FormTextAreaScrollView)?.readsFromStart = false
            text.wrappedValue = textView.string
            textView.needsDisplay = true
        }

        func focusChanged(_ focused: Bool) {
            DispatchQueue.main.async { [onFocusChanged] in
                onFocusChanged(focused)
            }
        }
    }
}

/// The text area's scroll view. Text put in before the view has its height is scrolled to make its first line visible in a viewport of
/// nothing, which leaves the top inset scrolled away once the view is laid out. While `readsFromStart` holds (new text from outside, until
/// the user types, focuses or scrolls) the view pulls any such scroll back to the start.
private final class FormTextAreaScrollView: NSScrollView {
    var readsFromStart = true
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main) { [weak self] _ in
            self?.pullBackToStart()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        observer.map(NotificationCenter.default.removeObserver)
    }

    override func scrollWheel(with event: NSEvent) {
        readsFromStart = false
        super.scrollWheel(with: event)
    }

    private func pullBackToStart() {
        guard readsFromStart, contentView.bounds.origin.y != 0 else {
            return
        }
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }
}

private final class FormTextAreaTextView: NSTextView {
    var onFirstResponderChange: ((Bool) -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), onKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    var placeholder: String = "" {
        didSet { needsDisplay = true }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            (enclosingScrollView as? FormTextAreaScrollView)?.readsFromStart = false
            onFirstResponderChange?(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFirstResponderChange?(false)
        }
        return resigned
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else {
            return
        }
        let lead = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
        let rect = NSRect(x: lead, y: textContainerInset.height, width: bounds.width - lead * 2, height: bounds.height - textContainerInset.height * 2)
        (placeholder as NSString).draw(in: rect, withAttributes: [
            .font: FormTextAreaMetrics.font,
            .foregroundColor: AppPalette.textMeta,
        ])
    }
}
