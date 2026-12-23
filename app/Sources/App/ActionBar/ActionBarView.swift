import AppKit
import QuestmasterCore
import SwiftUI

/// The action bar header over the terminal column: the tracker toggle at the leading end and the grouped buttons at
/// the trailing end, on the scooped panel `ActionBarShellView` draws. See `ActionBarMetrics` for the geometry and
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
            bar(form: ActionBarPageSwitch.measure().form(
                headerWidth: Double(proxy.size.width), otherContent: Double(ActionBarMetrics.contentBesideSwitch(on: page))
            ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
        // The header sits under the window's transparent titlebar, whose safe area would push the buttons down.
        .ignoresSafeArea()
    }

    /// The header carries what works on the page it is over (`HeaderButtons.on`). A button that goes with the page fades in or out
    /// (`standard`), and what stays and moves over (the switch, the second group) travels on the flight easing, with the page switch's own slide.
    private func bar(form: HeaderPageSwitch.Form) -> some View {
        let layout = HeaderButtons.on(page)
        return HStack(spacing: 0) {
            ForEach(layout.leading, id: \.self) { button in
                ActionBarButton(spec: spec(for: button)).transition(Self.fade)
            }
            ActionBarPageSwitch(
                measure: ActionBarPageSwitch.measure(),
                form: form,
                selected: model.isDashboardOpen ? .battleReport : .terminal,
                onSwitch: onToggleDashboard
            )
            .padding(.leading, layout.leading.isEmpty ? 0 : ActionBarMetrics.toggleGap)
            if model.isDashboardOpen, let dashboard = model.dashboard {
                ActionBarTally(summary: dashboard.page.summary)
                    .padding(.leading, ActionBarMetrics.toggleGap)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(Self.fade)
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: ActionBarMetrics.groupGap) {
                ForEach(Array(layout.groups.enumerated()), id: \.offset) { _, buttons in
                    HStack(spacing: ActionBarMetrics.buttonSeam) {
                        ForEach(buttons, id: \.self) { button in
                            ActionBarButton(spec: spec(for: button)).transition(Self.fade)
                        }
                    }
                }
            }
            ForEach(layout.trailing, id: \.self) { button in
                ActionBarButton(spec: spec(for: button))
                    .padding(.leading, ActionBarMetrics.toggleGap)
            }
        }
        .padding(.horizontal, ActionBarMetrics.endInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.snappyAnimation(.standard), value: model.isDashboardOpen)
    }

    private static var fade: AnyTransition { .opacity.animation(Motion.animation(.standard)) }

    /// A button's look and what it does, on the page that shows.
    private func spec(for button: HeaderButton) -> ActionBarButtonSpec {
        let navState = model.navigation
        let column = model.dashboard?.column ?? DashboardColumn()
        let onPage = model.isDashboardOpen
        switch button {
        case .trackerToggle:
            return ActionBarButtonSpec(
                icon: .trackerBanner,
                tooltip: tooltip(navState.trackerVisible ? "Hide Tracker" : "Show Tracker", Keymap.Command.toggleTracker),
                isActive: navState.trackerVisible,
                action: navState.trackerVisible ? onHideTracker : onShowTracker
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
        case .sidebar:
            // The tracker's binding on purpose: ⌘\ is the chord that works here (`PageChordPolicy`).
            let shown = model.dashboard?.sidebarShown ?? true
            return ActionBarButtonSpec(
                icon: .leftPanel,
                tooltip: tooltip(shown ? "Hide Sidebar" : "Show Sidebar", Keymap.Command.toggleTracker),
                isActive: shown,
                action: onToggleSidebar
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
    @State private var isHovered: Bool

    /// `startsHovered` lets a render fixture draw a button under the pointer without a mouse.
    init(spec: ActionBarButtonSpec, startsHovered: Bool = false) {
        self.spec = spec
        _isHovered = State(initialValue: startsHovered)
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
