import AppKit
import QuestmasterCore
import SwiftUI

/// Hosts `ActionBarView`, accepting the first click on its buttons even while the window is
/// inactive.
private final class ActionBarHostingView: NSHostingView<ActionBarView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// The header's AppKit host: the dock panels' scooped chrome (fill, border and shadow) at the header's own radius,
/// around the SwiftUI bar. `MainSplitView` lays it out over the terminal column.
final class ActionBarShellView: NSView {
    private let model = ActionBarModel()
    private let hostingView: ActionBarHostingView
    private var chrome: ScoopedLayerChrome!

    var onNewSession: (() -> Void)?
    var onShowTracker: (() -> Void)?
    var onHideTracker: (() -> Void)?
    var onToggleDashboard: (() -> Void)?
    var onOpenArtifacts: (() -> Void)?
    var onOpenQuests: (() -> Void)?
    var onOpenNewQuest: (() -> Void)?
    var onOpenWorkerChat: (() -> Void)?
    var onOpenWatcher: (() -> Void)?
    var onToggleSidebar: (() -> Void)?
    var onToggleRightColumn: (() -> Void)?
    var onToggleDashboardTerminal: (() -> Void)?
    var onToggleCaffeine: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    /// The Battle Report's store, whose session tally the header shows while the page does.
    var dashboard: DashboardStore? {
        didSet { model.dashboard = dashboard }
    }

    init() {
        hostingView = ActionBarHostingView(rootView: ActionBarView(
            model: model,
            onNewSession: {}, onShowTracker: {}, onHideTracker: {}, onToggleDashboard: {}, onOpenArtifacts: {}, onOpenQuests: {}, onOpenNewQuest: {},
            onOpenWorkerChat: {}, onOpenWatcher: {}, onToggleSidebar: {}, onToggleRightColumn: {}, onToggleDashboardTerminal: {}, onToggleCaffeine: {}, onOpenSettings: {}
        ))
        super.init(frame: .zero)

        hostingView.rootView = ActionBarView(
            model: model,
            onNewSession: { [weak self] in self?.onNewSession?() },
            onShowTracker: { [weak self] in self?.onShowTracker?() },
            onHideTracker: { [weak self] in self?.onHideTracker?() },
            onToggleDashboard: { [weak self] in self?.onToggleDashboard?() },
            onOpenArtifacts: { [weak self] in self?.onOpenArtifacts?() },
            onOpenQuests: { [weak self] in self?.onOpenQuests?() },
            onOpenNewQuest: { [weak self] in self?.onOpenNewQuest?() },
            onOpenWorkerChat: { [weak self] in self?.onOpenWorkerChat?() },
            onOpenWatcher: { [weak self] in self?.onOpenWatcher?() },
            onToggleSidebar: { [weak self] in self?.onToggleSidebar?() },
            onToggleRightColumn: { [weak self] in self?.onToggleRightColumn?() },
            onToggleDashboardTerminal: { [weak self] in self?.onToggleDashboardTerminal?() },
            onToggleCaffeine: { [weak self] in self?.onToggleCaffeine?() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() }
        )

        // The split view sets the header's frame; the bar's content mustn't push back on it.
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        chrome = ScoopedLayerChrome(view: self, content: hostingView, radius: ActionBarMetrics.scoopRadius, step: ActionBarMetrics.scoopStep)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Only the scooped shape takes clicks: a corner scooped away passes them to what lies beneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        chrome.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
    }

    override func layout() {
        super.layout()
        chrome.layout(bounds: bounds)
    }

    func update(navigation: AppNavigationState, dockPanels: DockPanels, dockContentMode: DockContentMode, isDashboardOpen: Bool = false) {
        model.isDashboardOpen = isDashboardOpen
        if model.navigation != navigation {
            model.navigation = navigation
        }
        if model.dockPanels != dockPanels {
            model.dockPanels = dockPanels
        }
        model.dockContentMode = dockContentMode
    }

    func updateCaffeine(_ active: Bool) {
        model.caffeineActive = active
    }
}
