import AppKit
import QuestmasterCore
import SwiftUI
import WebKit

/// The page's bar over the sessions list. At the left the filter chips, one for each filter that is set (`Project: ...`, `Status: ...`, each value
/// in its own colour, the x clearing that whole filter); at the right the card form's switch (collapse or expand the cards, filled while they are collapsed), the View button, which opens the menu of what the cards draw (`DashboardCardContent`), then the
/// funnel, which opens the Worker Log's Action dropdown. The Action ticks
/// never show as a chip here. The session tally is in the action bar header while the page shows (`ActionBarTally`).
struct DashboardSummaryBar: View {
    let store: DashboardStore

    var body: some View {
        HStack(spacing: DashboardLayout.summaryBarSpacing) {
            ForEach(store.filterChips) { chip in
                DashboardFilterChipView(chip: chip, onClear: { clear(chip.kind) })
            }
            Spacer(minLength: 0)
            ChromeIconButton(
                glyph: .icon(.viewCardCollapse),
                accessibilityLabel: store.cardForm.switchTitle,
                tooltip: store.cardForm.switchTitle,
                filled: store.cardForm.isCollapsed,
                action: store.toggleCardForm
            )
            ChromeIconButton(
                glyph: .icon(.viewCardLayout),
                accessibilityLabel: "View",
                tooltip: "View",
                filled: store.viewMenu.isOpen,
                action: store.toggleViewMenu
            )
            ChromeIconButton(
                glyph: .icon(.dockFilterFunnel),
                accessibilityLabel: "Filter Worker Log",
                tooltip: "Filter Worker Log (\(Keymap.badgeCharacter(for: .toggleFilterMenu) ?? ""))",
                action: store.toggleFilterMenu
            )
        }
        .dockTopBarIcons()
        .padding(.horizontal, DashboardLayout.rowPadding)
        .frame(height: DashboardLayout.summaryBarHeight)
    }

    private func clear(_ kind: DashboardFilterChip.Kind) {
        switch kind {
        case .project: store.clearProjectFilter()
        case .status: store.clearStatusFilter()
        }
    }
}

/// One filter chip: `Project:` or `Status:`, the values each in its own colour with commas between, a divider and the x.
struct DashboardFilterChipView: View {
    let chip: DashboardFilterChip
    let onClear: () -> Void

    var body: some View {
        ClearableChip(label: chip.label, accessibilityLabel: "Clear \(chip.kind.rawValue) filter", onClear: onClear) {
            values
                .font(AppFonts.chipValue.swiftUI)
                .lineLimit(1)
        }
    }

    private var values: Text {
        var text = Text("")
        for (index, value) in chip.values.enumerated() {
            if index > 0 {
                text = text + Text(", ").foregroundStyle(AppPalette.textMeta.swiftUI)
            }
            text = text + Text(value.text).foregroundStyle(color(for: value.tint).swiftUI)
        }
        return text
    }

    private func color(for tint: DashboardFilterChip.Tint) -> NSColor {
        switch tint {
        case .display(let name):
            return AppPalette.displayColor(name).map(TrackerNameplateColor.barLightness) ?? AppPalette.textBody
        case .status(let bucket):
            return TrackerRenderer.color(for: bucket.representativeKind)
        }
    }
}

/// The Battle Report page (the Dashboard): the sidebar (projects and Attention) at the left, a summary bar over every master's group in the
/// tracker's order, scrolling, the terminal column while it is open, and the detail pane at the right. Which columns show and how wide is `DashboardPageGeometry.plan`'s: the sidebar shows
/// while the user wants it and the page is wide enough.
struct DashboardRootView: View {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
    /// A click on an Unrated Quests row: the Quest Log opens on that quest.
    var onEditQuest: (String) -> Void = { _ in }
    /// A session action on a row (`WorkerLogSessionAction`), run as the tracker's own, from a row's context menu.
    var onSessionAction: (WorkerLogSessionAction, String) -> Bool = { _, _ in false }
    let onOpenPullRequest: (URL) -> Void
    /// An item of a pull request's context menu, on a card's line or a pane row, with its key and page. A diff opens in the page's terminal.
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    /// A click on an artifact in the pane: the right column's Artifacts panel opens it.
    var onOpenArtifact: (String) -> Void = { _ in }
    /// A click on a `+N` (a card's, or the pane's Artifacts section's): the panel opens on the list of that session's artifacts.
    var onShowArtifacts: (String) -> Void = { _ in }
    /// An artifact action of the Artifacts panel's title bar (copy the path, load it again) or of an artifact's context menu; the keys come
    /// through the page's own.
    var onArtifactAction: (DashboardArtifactAction, String) -> Void = { _, _ in }
    /// The keys go back to the page's view: after Esc in the message field, or when the field lost the keyboard.
    let onFocusPage: () -> Void
    /// The page's view takes the keyboard from what stood in the message field's place, without bringing the app forward.
    var onReclaimKeys: () -> Void = {}
    /// The Battle Report's own page: its live times stop while the terminal page shows.
    var page: PageVisibility = .alwaysShowing
    /// Where the sidebar and pane stand while the page switch runs (`DashboardSlideState`); nothing for a page built outside the shell.
    var slide: DashboardSlideState?
    /// The list's scroller, which the page switch reads the list's scroll view from (`PageRise`); the list makes its own when none is given.
    var scroller: DashboardListScroller?
    /// What the terminal column shows (`DashboardTerminalController.containerView`); a page built without one draws no column.
    var terminalView: NSView?
    /// Whether the terminal column is on a page that shows, so a covered terminal stops drawing.
    var onTerminalVisible: (Bool) -> Void = { _ in }

    var body: some View {
        GeometryReader { proxy in
            let terminalOpen = terminalView != nil && store.terminalOpen
            let plan = DashboardPageGeometry.plan(
                pageWidth: proxy.size.width, sidebarWanted: store.sidebarWanted, terminalOpen: terminalOpen,
                columnOpen: store.column.isOpen, viewerOpen: store.column.viewerArtifactID != nil
            )
            // A page laid out at no width (hidden under Zen Mode) says nothing about what fits.
            let fits: Bool? = proxy.size.width > 0 ? plan.columnFitsBesideTerminal : nil
            page(plan: plan)
            .onChange(of: fits, initial: true) { _, fits in
                guard let fits else {
                    return
                }
                let before = store.navigator.area
                store.setColumnFits(fits)
                // The column gave way under the keys (the message field, the pane): they went to the list, so the page's view takes the keyboard.
                if store.navigator.area != before {
                    onFocusPage()
                }
            }
            .onChange(of: store.pageKeysRequest) { _, _ in
                onReclaimKeys()
            }
            .onChange(of: terminalOpen && self.page.isShowing, initial: true) { _, visible in
                onTerminalVisible(visible)
            }
            .onChange(of: plan.sidebarShown, initial: true) { _, shown in
                store.setSidebarShown(shown)
            }
        }
        .environment(\.pageVisibility, self.page)
        .environment(\.dashboardSlide, slide)
    }

    /// Each column stands at its own edge of the page.
    private func page(plan: DashboardPagePlan) -> some View {
        let sidebarShown = plan.sidebarShown
        let columnShown = plan.columnShown
        let columnWidth = CGFloat(plan.columnWidth)
        let terminalWidth = plan.terminalWidth.map { CGFloat($0) }
        let listWidth = CGFloat(max(0, plan.listWidth))
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: DashboardLayout.summaryBarGap) {
                DashboardSummaryBar(store: store)
                list(listWidth: listWidth)
            }
            .frame(width: listWidth)
            .padding(.leading, sidebarShown ? DashboardLayout.sidebarWidth + DashboardLayout.columnGap : 0)
            if sidebarShown {
                DashboardSidebarView(store: store, navigation: navigation, onJump: onJump, onEditQuest: onEditQuest)
                    .equatable()
                    .dashboardEntrance(from: .leading)
            }
            if store.column.isOpen {
                rightColumn(plan: plan)
                    .dashboardEntrance(from: .trailing)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
            if let terminalView, let terminalWidth {
                DashboardTerminalColumn(
                    terminal: terminalView,
                    hasKeys: store.navigator.hasKeys(.terminal, modalDrawn: navigation.isModalDrawn),
                    width: terminalWidth
                )
                .padding(.trailing, columnShown ? columnWidth + DashboardLayout.columnGap : 0)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
        }
        .padding(DashboardLayout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            menus(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: columnWidth)
        }
        .background(AppPalette.window.swiftUI)
    }

    /// The right column's panel: the detail pane or the Artifacts panel.
    @ViewBuilder
    private func rightColumn(plan: DashboardPagePlan) -> some View {
        if store.column.panel == .detail {
            DashboardPaneView(
                pane: store.pane,
                store: store,
                hasKeys: store.navigator.hasKeys(.detail, modalDrawn: navigation.isModalDrawn),
                scroll: store.navigator.paneScroll,
                logScroll: store.navigator.logScroll,
                reveal: store.navigator.paneReveal,
                cursor: store.navigator.paneCursor,
                compose: composeBinding,
                onOpenPullRequest: onOpenPullRequest,
                onPullRequestMenu: onPullRequestMenu,
                onOpenArtifact: onOpenArtifact,
                onArtifactMenu: runArtifactMenu,
                onShowArtifacts: onShowArtifacts,
                width: CGFloat(plan.columnWidth)
            )
        } else {
            DashboardArtifactsPanel(
                store: store,
                hasKeys: store.navigator.hasKeys(.detail, modalDrawn: navigation.isModalDrawn),
                width: CGFloat(plan.columnWidth),
                onAction: onArtifactAction,
                onArtifactMenu: runArtifactMenu,
                onOpenURL: { NSWorkspace.shared.open($0) }
            )
        }
    }

    private var composeBinding: DashboardComposeBinding {
        DashboardComposeBinding(
            compose: store.compose,
            focused: store.navigator.hasKeys(.compose, modalDrawn: navigation.isModalDrawn),
            onKey: { store.composeKey($0, isRepeat: $1) },
            onSend: store.send,
            onPause: { store.pauseShown(includeWorkers: $0) },
            onLeave: onFocusPage,
            onFocusChanged: { store.composeFocusChanged($0) },
            prompt: DashboardPromptBinding(store: store, modalDrawn: navigation.isModalDrawn, onJump: onJump)
        )
    }

    /// A click on a row: the navigator selects it (and gives the list the keys), and a double click's jump goes to the App.
    private func click(_ id: String, count: Int) {
        if case .jump(let target) = store.navigator.click(id, count: count) {
            onJump(target)
        }
    }

    /// An item of a row's context menu: the store selects the row and does the page's own part (`DashboardStore.runRowMenu`), the App the rest.
    private func runRowMenu(_ action: DashboardRowMenuAction, on id: String) {
        switch store.runRowMenu(action, on: id) {
        case .jump(let target): onJump(target)
        case .sessionAction(let action, let target): _ = onSessionAction(action, target)
        default: break
        }
    }

    /// An item of an artifact's context menu. The panel opens an artifact as a click does; the menu here offers no mark or delete.
    private func runArtifactMenu(_ action: ArtifactMenuAction, on id: String) {
        switch action {
        case .open: onOpenArtifact(id)
        case .openExternal: onArtifactAction(.openExternal, id)
        case .copyID: onArtifactAction(.copyID, id)
        case .copyPath: onArtifactAction(.copyPath, id)
        case .toggleMark, .delete: break
        }
    }

    /// The open menu under its button, at the list column's right end: the Action dropdown under the funnel, the View menu under the button beside it. A click
    /// anywhere else closes it (only one is open at a time). The column beside it stands in for the pane, so the dropdown's column is as wide as the list's.
    @ViewBuilder
    private func menus(sidebarShown: Bool, terminalWidth: CGFloat?, columnShown: Bool, columnWidth: CGFloat) -> some View {
        if store.filterMenu.isOpen {
            menu(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: columnWidth, onClose: store.closeFilterMenu) {
                WorkerLogFilterPanel(
                    filter: store.filter,
                    cursor: store.filterMenu.cursor,
                    onToggle: store.toggleAction
                )
            }
        } else if store.viewMenu.isOpen {
            menu(sidebarShown: sidebarShown, terminalWidth: terminalWidth, columnShown: columnShown, columnWidth: columnWidth, onClose: store.closeViewMenu) {
                DashboardViewPanel(
                    shown: store.cardContent,
                    cursor: store.viewMenu.cursor,
                    onToggle: store.toggleCardContent
                )
            }
        }
    }

    private func menu<Panel: View>(
        sidebarShown: Bool, terminalWidth: CGFloat?, columnShown: Bool, columnWidth: CGFloat, onClose: @escaping () -> Void,
        @ViewBuilder panel: () -> Panel
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
            HStack(alignment: .top, spacing: DashboardLayout.columnGap) {
                if sidebarShown {
                    Color.clear.frame(width: DashboardLayout.sidebarWidth)
                }
                panel()
                    .padding(.top, DashboardLayout.summaryBarHeight + DashboardLayout.summaryBarGap)
                    .padding(.trailing, DashboardLayout.rowPadding)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                if let terminalWidth {
                    Color.clear.frame(width: terminalWidth)
                }
                if columnShown {
                    Color.clear.frame(width: columnWidth)
                }
            }
            .padding(DashboardLayout.inset)
        }
    }

    @ViewBuilder
    private func list(listWidth: CGFloat) -> some View {
        switch store.listContent {
        case .loading:
            DashboardListSkeleton()
        case .message(let message):
            StatusMessagePane(message: message, alignment: .center, textAlignment: .center, frameAlignment: .center)
        case .empty:
            EmptyState()
        case .sessions:
            DashboardListView(
                page: store.page,
                navigator: store.navigator,
                areaFocused: store.navigator.hasKeys(.sessions, modalDrawn: navigation.isModalDrawn),
                modalDrawn: navigation.isModalDrawn,
                listWidth: listWidth,
                cardContent: store.cardContent,
                cardForms: store.cardForms,
                onClick: click,
                onRowMenu: runRowMenu,
                onOpenPullRequest: onOpenPullRequest,
                onPullRequestMenu: onPullRequestMenu,
                onOpenArtifact: onOpenArtifact,
                onArtifactMenu: runArtifactMenu,
                onShowArtifacts: onShowArtifacts,
                injectedScroller: scroller
            )
            // Nothing in the list draws past its own frame, so no row reaches under the pane.
            .frame(width: listWidth)
            .clipped()
        }
    }
}

/// What the Dashboard page reads and what its clicks do, handed to the shell when it builds the window.
struct DashboardWiring {
    let navigation: NavigationStore
    let store: DashboardStore
    let onJump: (String) -> Void
    let onEditQuest: (String) -> Void
    let onSessionAction: (WorkerLogSessionAction, String) -> Bool
    let onOpenPullRequest: (URL) -> Void
    let onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void
    let onOpenArtifact: (String) -> Void
    let onShowArtifacts: (String) -> Void
    let onArtifactAction: (DashboardArtifactAction, String) -> Void
    let onFocusPage: () -> Void
    let onReclaimKeys: () -> Void
    let terminalView: NSView
    let onTerminalVisible: (Bool) -> Void
}

/// Hosts the page. It takes the keys while it shows and hands each plain press to `onPress` (the navigator decides what it means); the
/// press is always taken, so none reaches the terminal beneath. ⌘ chords are the menu's and the key monitor's.
final class DashboardHostingView: NSHostingView<DashboardRootView> {
    /// The press, and whether it is a key held down.
    var onPress: ((Keymap.KeyPress, Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A plain press made while a web view in the page (the Artifacts viewer) has the keys, which `performKeyEquivalent` takes before the
    /// web view's own `keyDown`, as the dock's pane does for its viewer. It reaches the page's keys through `onViewerPress`, which first
    /// gives the column the keys.
    var onViewerPress: ((Keymap.KeyPress, Bool) -> Void)?

    override func keyDown(with event: NSEvent) {
        onPress?(event.keymapPress, event.isARepeat)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard Self.viewerOwnsKeyFocus(in: self), event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        onViewerPress?(event.keymapPress, event.isARepeat)
        return true
    }

    /// Whether the first responder is a web view in `view`, or a view inside one.
    static func viewerOwnsKeyFocus(in view: NSView) -> Bool {
        var responder = view.window?.firstResponder as? NSView
        while let current = responder, current !== view {
            if current is WKWebView {
                return current.isDescendant(of: view)
            }
            responder = current.superview
        }
        return false
    }

    func focus(in window: NSWindow?) {
        window?.makeFirstResponder(self)
    }
}
