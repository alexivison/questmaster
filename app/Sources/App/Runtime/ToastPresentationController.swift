import AppKit
import SwiftUI

@MainActor
final class ToastPresentationController {
    private let window: () -> NSWindow?
    private var toastView: ToastHostingView?
    private var dismissWorkItem: DispatchWorkItem?
    private var presentationID = 0

    init(window: @escaping () -> NSWindow?) {
        self.window = window
    }

    func show(_ message: String, lineLimit: Int = ToastBanner.lineLimit, lifetime: TimeInterval = ToastBanner.lifetime) {
        let cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMessage.isEmpty, let contentView = window()?.contentView else {
            return
        }

        let view: ToastHostingView
        if let toastView {
            view = toastView
        } else {
            view = ToastHostingView(rootView: ToastBanner(message: cleanMessage, lineLimit: lineLimit))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isHidden = true
            contentView.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                // The hosting view reaches `shadowMargin` past the card, so the card is what keeps
                // the shell gap above the window's bottom edge.
                view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: ToastBanner.shadowMargin - ShellMetrics.gap),
                view.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: Space.section - ToastBanner.shadowMargin),
                view.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: ToastBanner.shadowMargin - Space.section),
            ])
            toastView = view
        }

        view.rootView = ToastBanner(message: cleanMessage, lineLimit: lineLimit)
        presentationID += 1
        let currentPresentationID = presentationID
        // Only a toast coming onto the screen slides: one still up, or still fading out, changes where it stands.
        if view.isHidden {
            view.alphaValue = 0
            view.isHidden = false
            slideUp(view, in: contentView)
        }
        NSAnimationContext.runAnimationGroup { context in
            Motion.configure(context, .standard)
            view.animator().alphaValue = 1
        }
        NSAccessibility.post(
            element: view,
            notification: .announcementRequested,
            userInfo: [
                .announcement: cleanMessage,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        dismissWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.hideToast(presentationID: currentPresentationID)
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: workItem)
    }

    /// Raises the toast from the window's bottom edge, its card's top starting on the edge. The layer moves, not the
    /// layout, so a message replaced on the way doesn't start the slide again.
    private func slideUp(_ view: NSView, in contentView: NSView) {
        guard !Motion.reducesMotion() else {
            return
        }
        contentView.layoutSubtreeIfNeeded()
        let distance = view.bounds.height - 2 * ToastBanner.shadowMargin + ShellMetrics.gap
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = contentView.isFlipped ? distance : -distance
        slide.toValue = 0
        slide.duration = Motion.duration(.standard)
        slide.timingFunction = Motion.timingFunction
        view.layer?.add(slide, forKey: "toast.slide")
    }

    private func hideToast(presentationID: Int) {
        guard presentationID == self.presentationID, let toastView else {
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            Motion.configure(context, .standard)
            toastView.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard presentationID == self?.presentationID else {
                    return
                }
                self?.toastView?.isHidden = true
            }
        }
    }
}

private final class ToastHostingView: NSHostingView<ToastBanner> {
    override var isOpaque: Bool {
        false
    }
}

struct ToastBanner: View {
    static let maxWidth: CGFloat = 360
    static let lineLimit = 2
    static let lifetime: TimeInterval = 2
    /// The scoop's reach and its step, smaller than a panel's to suit a one-line toast (47 high).
    static let scoopRadius: CGFloat = 10
    static let scoopStep: CGFloat = 2
    /// Room the hosting view keeps around the card for its raised shadow (`Elevation.raised.bleed`), which the view's
    /// bounds would clip.
    static let shadowMargin = Space.item
    let message: String
    let lineLimit: Int

    var body: some View {
        Text(message)
            .font(AppFonts.body.swiftUI)
            .foregroundStyle(AppPalette.text.swiftUI)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .padding(.vertical, Space.row + Space.item)
            .padding(.horizontal, Space.section)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .scoopedPanel(
            fill: AppPalette.item,
            border: AppPalette.controlBorder,
            radius: Self.scoopRadius,
            step: Self.scoopStep,
            elevation: .raised
        )
        .padding(Self.shadowMargin)
        .help(message)
    }
}
