import AppKit
import QuestmasterCore
import SwiftUI

/// The action bar header over the terminal column: the page switch in the centre and the grouped buttons at both ends,
/// on the scooped panel `ActionBarShellView` draws. See `ActionBarMetrics` for the geometry and
/// `ActionBarButtonLook` for the states.

private func tooltip(_ label: String, _ binding: Keymap.CommandBinding) -> String {
    "\(label)  \(binding.displayGlyph)"
}

@Observable
final class ActionBarModel {
    var navigation: AppNavigationState
    var caffeineActive: Bool
    /// The bottom panel's content: artifacts or the worker chat.
    var dockContentMode: DockContentMode
    var dockPanels: DockPanels
    /// The Dashboard page shows.
    var isDashboardOpen: Bool
    /// The page's store: its session tally shows in the header while the page does. Read in the view, so a change redraws the header.
    var dashboard: DashboardStore?

    init(
        navigation: AppNavigationState = AppNavigationState(),
        caffeineActive: Bool = false,
        dockContentMode: DockContentMode = .artifacts,
        dockPanels: DockPanels = DockPanels(),
        isDashboardOpen: Bool = false
    ) {
        self.navigation = navigation
        self.caffeineActive = caffeineActive
        self.dockContentMode = dockContentMode
        self.dockPanels = dockPanels
        self.isDashboardOpen = isDashboardOpen
    }
}

struct ActionBarView: View {
    let model: ActionBarModel
    let onNewSession: () -> Void
    let onShowTracker: () -> Void
    let onHideTracker: () -> Void
    let onToggleDashboard: () -> Void
    let onOpenArtifacts: () -> Void
    let onOpenQuests: () -> Void
    let onOpenNewQuest: () -> Void
    let onOpenWorkerChat: () -> Void
    let onOpenWatcher: () -> Void
    let onToggleSidebar: () -> Void
    let onToggleRightColumn: () -> Void
    let onToggleDashboardTerminal: () -> Void
    let onToggleCaffeine: () -> Void
    let onOpenSettings: () -> Void

    private var page: HeaderPageSwitch.Page { model.isDashboardOpen ? .battleReport : .terminal }

    var body: some View {
        GeometryReader { proxy in
            bar(width: Double(proxy.size.width))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
        // The header sits under the window's transparent titlebar, whose safe area would push the buttons down.
        .ignoresSafeArea()
    }

    /// The header carries what works on the page it is over (`HeaderButtons.on`), with the page switch in its centre. A button that goes with the
    /// page fades in or out (`standard`), and what stays and moves over travels on the flight easing, with the page switch's own slide.
    private func bar(width: Double) -> some View {
        let layout = HeaderButtons.on(page)
        let measure = ActionBarPageSwitch.measure()
        let leading = Double(ActionBarMetrics.sideRoom(layout.leading))
        let trailing = Double(ActionBarMetrics.sideRoom(layout.trailing))
        let form = measure.form(headerWidth: width, leading: leading, trailing: trailing)
        let switchX = measure.x(headerWidth: width, leading: leading, trailing: trailing, form: form)
        return HStack(spacing: 0) {
            buttonGroups(layout.leading)
            // The tally is drawn over the room before the switch, so its width never moves the switch.
            Spacer(minLength: 0)
                .frame(width: CGFloat(switchX - leading) + ActionBarMetrics.switchGap)
                .overlay(alignment: .leading) {
                    if model.isDashboardOpen, let dashboard = model.dashboard {
                        ActionBarTally(summary: dashboard.page.summary)
                            .padding(.horizontal, ActionBarMetrics.tallyGap)
                            .transition(Self.fade)
                    }
                }
            ActionBarPageSwitch(measure: measure, form: form, selected: page, onSwitch: onToggleDashboard)
            Spacer(minLength: 0)
            buttonGroups(layout.trailing)
        }
        .padding(.horizontal, ActionBarMetrics.endInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.snappyAnimation(.standard), value: model.isDashboardOpen)
    }

    private func buttonGroups(_ groups: [[HeaderButton]]) -> some View {
        HStack(spacing: ActionBarMetrics.groupGap) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, buttons in
                HStack(spacing: ActionBarMetrics.buttonSeam) {
                    ForEach(buttons, id: \.self) { button in
                        ActionBarButton(spec: spec(for: button)).transition(Self.fade)
                    }
                }
            }
        }
    }

    private static var fade: AnyTransition { .opacity.animation(Motion.animation(.standard)) }

    /// A button's look and what it does, on the page that shows.
    private func spec(for button: HeaderButton) -> ActionBarButtonSpec {
        let navState = model.navigation
        let column = model.dashboard?.column ?? DashboardColumn()
        let onPage = model.isDashboardOpen
        switch button {
        case .leftPanel:
            // ⌘\ on both pages: the tracker in the terminal view, the sidebar on the page (`PageChordPolicy`).
            let shown = onPage ? model.dashboard?.sidebarShown ?? true : navState.trackerVisible
            let label = (shown ? "Hide " : "Show ") + (onPage ? "Sidebar" : "Tracker")
            return ActionBarButtonSpec(
                icon: .leftPanel,
                tooltip: tooltip(label, Keymap.Command.toggleTracker),
                isActive: shown,
                action: onPage ? onToggleSidebar : (shown ? onHideTracker : onShowTracker)
            )
        case .newSession:
            return ActionBarButtonSpec(icon: .newSessionHelm, tooltip: tooltip("New Session", Keymap.Command.newSession), action: onNewSession)
        case .questLog:
            return ActionBarButtonSpec(icon: .questLogScroll, tooltip: tooltip("Quest Log", Keymap.Command.toggleQuestLog), action: onOpenQuests)
        case .newQuest:
            return ActionBarButtonSpec(icon: .newQuestScrollQuill, tooltip: tooltip("New Quest", Keymap.Command.newQuest), action: onOpenNewQuest)
        case .settings:
            return ActionBarButtonSpec(icon: .settingsCog, tooltip: tooltip("Settings", Keymap.Command.settings), action: onOpenSettings)
        case .artifacts:
            // On the page it switches the right column between the detail pane and the Artifacts panel; in the terminal view it opens the dock's.
            let open = onPage ? column.showsArtifacts : model.dockPanels.bottom && model.dockContentMode == .artifacts
            let label = onPage ? (open ? "Show Details" : "Show Artifacts") : "Open Artifacts"
            return ActionBarButtonSpec(icon: .artifactsBedrollPack, tooltip: tooltip(label, Keymap.Command.toggleDock), isActive: open, action: onOpenArtifacts)
        case .workerLog:
            return ActionBarButtonSpec(
                icon: .workerLogConversation,
                tooltip: tooltip("Open Worker Log", Keymap.Command.toggleWorkerChatDock),
                isActive: model.dockPanels.bottom && model.dockContentMode == .workerChat,
                action: onOpenWorkerChat
            )
        case .watcher:
            return ActionBarButtonSpec(
                icon: .watcherEye, tooltip: tooltip("Open Watcher", Keymap.Command.toggleWatcherDock), isActive: model.dockPanels.top, action: onOpenWatcher
            )
        case .dashboardTerminal:
            let open = model.dashboard?.terminalOpen ?? false
            return ActionBarButtonSpec(
                icon: .terminalPanel,
                tooltip: tooltip(open ? "Hide Terminal" : "Show Terminal", Keymap.Command.toggleDashboardTerminal),
                isActive: open,
                action: onToggleDashboardTerminal
            )
        case .rightColumn:
            return ActionBarButtonSpec(
                icon: .rightPanel,
                tooltip: tooltip(column.isOpen ? "Hide Right Column" : "Show Right Column", Keymap.Command.toggleRightColumn),
                isActive: column.isOpen,
                action: onToggleRightColumn
            )
        case .caffeinate:
            return ActionBarButtonSpec(
                icon: .keepAwakeBolt, tooltip: tooltip("Caffeinate", Keymap.Command.toggleCaffeine), isOn: model.caffeineActive, action: onToggleCaffeine
            )
        }
    }
}

struct ActionBarButtonSpec {
    let icon: AppIcon
    let tooltip: String
    /// What it opens shows (the tracker, a dock panel).
    var isActive = false
    /// A toggle that is on (caffeinate).
    var isOn = false
    let action: () -> Void
}

/// One button, drawn from its `ActionBarButtonLook`: the look's fill and border, its icon in the look's colour and drawing,
/// and on a toggle that is on, the brass inner glow with the working spinner turning round the border. The view only
/// tracks the pointer; the look decides what each state shows.
struct ActionBarButton: View {
    let spec: ActionBarButtonSpec
    @State private var isHovered = false

    init(spec: ActionBarButtonSpec) {
        self.spec = spec
    }

    var body: some View {
        let look = ActionBarButtonLook.of(active: spec.isActive, on: spec.isOn, hovered: isHovered)
        let shape = RoundedRectangle(cornerRadius: ActionBarMetrics.buttonRadius)
        Button(action: spec.action) {
            shape.fill(look.fill.color.swiftUI)
                .overlay { OnLookGlow(look: look.on, shape: AnyShape(shape), band: Token.Size.glowRing) }
                .overlay(shape.strokeBorder(look.border.color.swiftUI, lineWidth: 1))
                .overlay {
                    OnLookSpinner(look: look.on, cornerRadius: ActionBarMetrics.buttonRadius, stroke: ActionBarMetrics.spinnerStroke)
                }
                .overlay {
                    if let image = spec.icon.image(
                        glyphSide: ActionBarMetrics.iconSide,
                        tint: look.icon.color,
                        filled: look.filled
                    ) {
                        Image(nsImage: image)
                    }
                }
        }
        .buttonStyle(.plain)
        .frame(width: ActionBarMetrics.buttonSize, height: ActionBarMetrics.buttonSize)
        .onHover { isHovered = $0 }
        .help(spec.tooltip)
    }
}

/// The header's empty space moves the window, as the titlebar strip it covers would.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
