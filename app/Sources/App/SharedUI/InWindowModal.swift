import AppKit
import Combine
import QuestmasterCore
import SwiftUI

/// The app's modals, drawn inside the main window instead of as system sheets. SwiftUI's `.sheet` on macOS
/// is a titled sheet window whose frame puts a visual-effect panel, a rounded corner mask and a light edge
/// behind the content, and none of that can be cleared reliably, so the scooped corners would show it.
/// Every modal, the Quest Log included, is pushed here and drawn by `InWindowModalHost`, newest on top; only the
/// top open modal takes keys (`SheetKeyEventMonitor`), so Esc closes modals in stack order.
@MainActor
final class InWindowModalStack: ObservableObject {
    // ponytail: one stack for the app's one main window; give each window its own if the app ever opens more.
    static let shared = InWindowModalStack()

    struct Entry: Identifiable {
        let id: AnyHashable
        var kind: ModalKind = .other
        let view: AnyView
    }

    /// Every open modal, oldest first.
    @Published private(set) var entries: [Entry] = []

    /// No modal is open.
    var isEmpty: Bool { entries.isEmpty }

    /// The newest open modal: the one that takes the keys.
    var top: Entry? { entries.last }

    /// Whether the modal `id` takes the keys; nil is a view outside the stack, which always does.
    func isTop(_ id: AnyHashable?) -> Bool {
        id == nil || top?.id == id
    }

    /// How a global modal command (a shortcut, menu or the action bar) lands on this stack.
    func route(_ command: GlobalModalCommand) -> ModalCommandRoute {
        ModalCommandRouting.route(command, top: top?.kind)
    }

    func present(id: AnyHashable, kind: ModalKind = .other, _ view: AnyView) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, kind: kind, view: view))
    }

    func dismiss(id: AnyHashable) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return
        }
        entries.remove(at: index)
    }
}

private struct InWindowModalStackKey: EnvironmentKey {
    @MainActor static var defaultValue: InWindowModalStack { .shared }
}

/// What every in-window modal shares about the window it is drawn over.
enum InWindowModal {
    /// The gap kept between a modal and the window's edge, on each side: the shell gap.
    static var margin: CGFloat { ShellMetrics.gap }
}

private struct ModalRoomKey: EnvironmentKey {
    static let defaultValue: CGSize? = nil
}

private struct InWindowModalEntryIDKey: EnvironmentKey {
    static let defaultValue: AnyHashable? = nil
}

extension EnvironmentValues {
    var inWindowModalStack: InWindowModalStack {
        get { self[InWindowModalStackKey.self] }
        set { self[InWindowModalStackKey.self] = newValue }
    }

    /// The room a modal has: the window's area less `InWindowModal.margin` on each side, current as the window resizes. nil outside
    /// the stack. Most modals have a fixed size and ignore it; the host scales them down to fit.
    var modalRoom: CGSize? {
        get { self[ModalRoomKey.self] }
        set { self[ModalRoomKey.self] = newValue }
    }

    /// The stack entry this view is drawn in, nil outside the stack.
    var inWindowModalEntryID: AnyHashable? {
        get { self[InWindowModalEntryIDKey.self] }
        set { self[InWindowModalEntryIDKey.self] = newValue }
    }

    /// Whether a view drawn here may take keyboard focus, asked when the grab runs: outside the stack always;
    /// inside it only while its modal is open and on top, as `SheetKeyEventMonitor` takes keys. A modal closed by
    /// the time a queued grab runs never takes focus back from where the shell put it.
    var modalAllowsFocus: @MainActor () -> Bool {
        { [stack = inWindowModalStack, entryID = inWindowModalEntryID] in stack.isTop(entryID) }
    }
}

extension View {
    /// Drop-in for `.sheet(item:)`: presents `content` as an in-window modal while `item` is non-nil.
    func inWindowSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(InWindowSheetModifier(item: item, sheet: content))
    }
}

private struct InWindowSheetModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let sheet: (Item) -> Sheet
    @Environment(\.inWindowModalStack) private var stack
    /// Scopes the entry id to this modifier, so two presenters can't collide on equal item ids.
    @State private var token = UUID()
    @State private var presentedID: AnyHashable?

    func body(content: Content) -> some View {
        content
            .onAppear(perform: sync)
            .onChange(of: item.map { AnyHashable($0.id) }) { _, _ in sync() }
            .onDisappear {
                if let presentedID {
                    stack.dismiss(id: presentedID)
                }
            }
    }

    private func sync() {
        let next = item.map { AnyHashable([AnyHashable(token), AnyHashable($0.id)]) }
        guard next != presentedID else {
            return
        }
        if let presentedID {
            stack.dismiss(id: presentedID)
        }
        if let item, let next {
            stack.present(id: next, AnyView(sheet(item)))
        }
        presentedID = next
    }
}

/// One modal over the window: a hit-testable scrim, so clicks never reach the panes underneath, and the
/// modal centred and scaled down to fit a window shorter or narrower than it.
struct ModalLayer<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.inWindowModalStack) private var stack
    @Environment(\.inWindowModalEntryID) private var entryID

    private static var scrimOpacity: Double { 0.35 }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                AppPalette.shadow.swiftUI.opacity(Self.scrimOpacity)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                ModalFittedContent(rootView: AnyView(content
                    .fixedSize()
                    .environment(\.modalRoom, CGSize(
                        width: max(0, proxy.size.width - 2 * InWindowModal.margin),
                        height: max(0, proxy.size.height - 2 * InWindowModal.margin)
                    ))
                    .environment(\.inWindowModalStack, stack)
                    .environment(\.inWindowModalEntryID, entryID)))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }
}

/// A modal's content, hosted in AppKit. The fit to the window is view scaling (`ModalFitView`), so events, tracking
/// areas and text geometry follow it.
private struct ModalFittedContent: NSViewRepresentable {
    let rootView: AnyView

    func makeNSView(context: Context) -> ModalFitView {
        ModalFitView()
    }

    func updateNSView(_ view: ModalFitView, context: Context) {
        view.update(rootView: rootView)
    }
}

/// The hosted content. Its size comes from SwiftUI after the first layout, so it reports each layout to its owner, which
/// refits the modal then.
private final class ModalHostingView: NSHostingView<AnyView> {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Scales the modal about its centre to fit the window. The fit is the view's own bounds: they are the frame divided by
/// the fit, centred on the frame, so the content lays out at its real size and AppKit maps every event, hit test and
/// tracking area through the fit.
private final class ModalFitView: NSView {
    private let hosting = ModalHostingView(rootView: AnyView(EmptyView()))

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.onLayout = { [weak self] in self?.applyFit() }
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(rootView: AnyView) {
        hosting.rootView = rootView
        applyFit()
    }

    override func layout() {
        super.layout()
        applyFit()
    }

    /// The scale that fits the content in the window with the shell gap around it, at most 1. nil until the window and
    /// the content have a size: no scale is applied before then.
    private func fitScale() -> CGFloat? {
        let content = hosting.intrinsicContentSize
        guard frame.width > 0, frame.height > 0, content.width > 0, content.height > 0 else {
            return nil
        }
        let margin = InWindowModal.margin * 2
        return max(0.1, min(1, (frame.width - margin) / content.width, (frame.height - margin) / content.height))
    }

    private func applyFit() {
        guard let fit = fitScale() else {
            return
        }
        let fitBounds = Self.centredBounds(frame: frame.size, scale: fit)
        if !Self.sameRect(bounds, fitBounds) {
            bounds = fitBounds
        }
        placeHosting()
    }

    /// Centres the hosted content at its intrinsic size, by hand: Auto Layout rounds a view's frame to whole device pixels,
    /// and under a fractional fit that shortened the sheet by a point on a 1x display.
    private func placeHosting() {
        let size = hosting.intrinsicContentSize
        hosting.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The bounds that show the frame at `scale`, centred so the frame's centre stays the centre of the scaled content.
    private static func centredBounds(frame size: CGSize, scale: CGFloat) -> CGRect {
        let shown = CGSize(width: size.width / scale, height: size.height / scale)
        return CGRect(
            origin: CGPoint(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2),
            size: shown
        )
    }

    private static func sameRect(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let tolerance: CGFloat = 0.5
        return abs(lhs.minX - rhs.minX) < tolerance && abs(lhs.minY - rhs.minY) < tolerance
            && abs(lhs.width - rhs.width) < tolerance && abs(lhs.height - rhs.height) < tolerance
    }
}

struct InWindowModalStackView: View {
    @ObservedObject var stack: InWindowModalStack

    var body: some View {
        ZStack {
            ForEach(stack.entries) { entry in
                ModalLayer { entry.view }
                    .environment(\.inWindowModalStack, stack)
                    .environment(\.inWindowModalEntryID, entry.id)
            }
        }
    }
}

/// Draws the modal stack over the whole window. Hidden while the stack is empty so it never takes a click.
/// Whenever a modal opens the host takes first responder until the modal's own text field takes focus.
/// When a modal closes, focus goes back to what had it in the modal it uncovers (the host when that is gone).
/// Once the last modal closes, focus goes back to what had it before the first one opened, or to
/// `onEmpty` when that is gone or a shell focus request came in meanwhile (`deferFocus`).
final class InWindowModalHost: NSHostingView<InWindowModalStackView> {
    var onEmpty: (() -> Void)?
    /// A modal started or stopped being drawn: the panes under it lose or get back their focus looks.
    var onDrawingChange: (() -> Void)?
    private var subscription: AnyCancellable?
    private var openCount = 0
    private var topID: AnyHashable?
    private var focusBeforeModals: FocusRecord?
    /// What had focus in each modal when a child covered it.
    private var focusUnderChild: [AnyHashable: FocusRecord] = [:]

    /// A view that had focus, with a text field's whole selection, so typing carries on where it was.
    private struct FocusRecord {
        weak var responder: NSResponder?
        let selection: NSRange?

        /// `responder`: the focus target (a field, not its field editor).
        init?(_ responder: NSResponder?) {
            guard let responder else {
                return nil
            }
            self.responder = responder
            selection = (responder as? NSTextField)?.currentEditor()?.selectedRange
        }
    }

    init(stack: InWindowModalStack) {
        super.init(rootView: InWindowModalStackView(stack: stack))
        // Sized only by the edges it's pinned to: by default a hosting view publishes its content's size as
        // constraints, which would drag the window toward the modal's size.
        sizingOptions = []
        isHidden = stack.entries.isEmpty
        openCount = stack.entries.count
        topID = stack.top?.id
        subscription = stack.$entries.sink { [weak self] entries in
            self?.entriesWillChange(to: entries)
        }
    }

    @available(*, unavailable)
    required init(rootView: InWindowModalStackView) {
        fatalError("init(rootView:) has not been implemented")
    }

    @available(*, unavailable)
    @MainActor dynamic required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// Whether a modal is drawn: the keys go to the modals, not the panes.
    var isDrawing: Bool { !isHidden }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The sheet's key monitor has already seen the press. If there is no focused field, discard it here.
    override func keyDown(with event: NSEvent) {}

    /// Keep AppKit's field editor when it belongs to a modal field. Reclaim focus from any pane below the overlay.
    func keepKeyFocus() -> Bool {
        guard let window else { return false }
        if let view = Self.focusTarget(window.firstResponder) as? NSView, view === self || view.isDescendant(of: self) {
            return true
        }
        window.makeFirstResponder(self)
        return window.firstResponder === self
    }

    /// A shell focus request (a region, the terminal, the dock) while a modal is drawn: the keys stay on the
    /// modal, and the request replaces the focus recorded before the first modal, so `onEmpty` carries it out
    /// once the last modal closes. False when nothing is drawn and the caller should focus now.
    func deferFocus() -> Bool {
        guard !isHidden else {
            return false
        }
        focusBeforeModals = nil
        return true
    }

    /// Visible while a modal is open. Runs before `entries` changes, from whichever path opened or closed a modal.
    private func entriesWillChange(to entries: [InWindowModalStack.Entry]) {
        let wasDrawing = !isHidden
        if !wasDrawing, !entries.isEmpty {
            focusBeforeModals = FocusRecord(Self.focusTarget(window?.firstResponder))
        }
        isHidden = entries.isEmpty
        if wasDrawing != isDrawing {
            onDrawingChange?()
        }
        let nextTopID = entries.last?.id
        if entries.count > openCount, let topID, let record = FocusRecord(Self.focusTarget(window?.firstResponder)) {
            focusUnderChild[topID] = record
        }
        if entries.count != openCount, !entries.isEmpty {
            let uncovered = nextTopID.flatMap { focusUnderChild[$0] }
            if !refocus(uncovered) {
                window?.makeFirstResponder(self)
            }
        }
        focusUnderChild = focusUnderChild.filter { id, _ in id != nextTopID && entries.contains { $0.id == id } }
        openCount = entries.count
        topID = nextTopID
        if wasDrawing, entries.isEmpty {
            restoreFocus()
        }
    }

    private func restoreFocus() {
        if !refocus(focusBeforeModals) {
            onEmpty?()
        }
    }

    private func refocus(_ record: FocusRecord?) -> Bool {
        guard let view = record?.responder as? NSView, let window, view.window === window, window.makeFirstResponder(view) else {
            return false
        }
        // Taking focus selects a field's whole text; put its selection back, clamped to the text it has now, so
        // typing doesn't replace it.
        if let selection = record?.selection, let editor = (view as? NSTextField)?.currentEditor() {
            let length = (editor.string as NSString).length
            let location = min(selection.location, length)
            editor.selectedRange = NSRange(location: location, length: min(selection.length, length - location))
        }
        return true
    }

    /// A text field being edited reports the window's shared field editor; focus goes back to the field itself.
    /// The window itself (nothing focused) counts as nothing.
    private static func focusTarget(_ responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field
        }
        return responder is NSWindow ? nil : responder
    }
}
