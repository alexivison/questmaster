import AppKit
import QuestmasterCore
import SwiftUI
import WebKit

/// The Battle Report's Artifacts panel: the right column's other panel, in the detail pane's place at its full height and width. It is the dock's
/// own artifact list and viewer (`ArtifactDockView`, the dock's title bar `DockTopBar`) fed from the page: the list is what the cursor's group
/// registered (a master's group, a worker's own: the pane's Artifacts section, whole), with no Session/All tabs or filter, and it follows the cursor.
/// Core decides the route and the cursor (`DashboardColumn`, `DashboardNavigator`); this draws them.
struct DashboardArtifactsPanel: View {
    let store: DashboardStore
    /// The column has the keys: its frame lifts one step.
    let hasKeys: Bool
    /// The right column's width (`DashboardPagePlan.columnWidth`).
    var width = DashboardLayout.paneWidth
    let onAction: (DashboardArtifactAction, String) -> Void
    /// An item of a row's context menu.
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    let onOpenURL: (URL) -> Void

    var body: some View {
        let navigator = store.navigator
        let column = navigator.column
        let model = Self.model(pane: store.pane, store: store, cursor: navigator.artifactCursor, route: column.route, reloadNonce: navigator.viewerReloadNonce)
        VStack(spacing: 0) {
            DockTopBar(
                model: DockChromeModel(topBar: Self.topBar(model)),
                onBack: { _ in _ = navigator.stepBackColumn() },
                onCopyArtifactPath: { column.viewerArtifactID.map { onAction(.copyPath, $0) } },
                onRefreshArtifact: { column.viewerArtifactID.map { onAction(.refresh, $0) } },
                onToggleLogFilter: {},
                onToggleFullTranscript: {},
                onDismissLogFilter: {},
                onHideDock: { navigator.toggleArtifacts() }
            )
            ArtifactDockView(
                model: model,
                onSelectArtifact: { navigator.openArtifact($0) },
                onToggleArtifact: { _ in },
                onSetScope: { _ in },
                onSetFilterQuery: { _ in },
                onRemoveFilterToken: { _ in },
                onSelectFilterSuggestion: { _ in },
                onFilterCommand: { _ in false },
                onFilterEndEditing: {},
                onOpenExternal: onOpenURL,
                onArtifactMenu: onArtifactMenu,
                areaFocused: hasKeys,
                showsScope: false,
                managesArtifacts: false
            )
            .background(DashboardViewerScroller(request: navigator.viewerScroll))
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppPalette.panel.swiftUI)
        .scoopedPanel(border: OutlineLook.frame(focused: hasKeys).border.color)
    }

    /// The dock's model for the page: the cursor's group's artifacts, the cursor on its row, and either the list or the open artifact.
    static func model(pane: DashboardPane?, store: DashboardStore, cursor: String?, route: DashboardColumn.Route, reloadNonce: Int) -> ArtifactDockModel {
        let listed = pane?.artifacts.listed ?? []
        let sessionID = pane?.entry.id ?? ""
        var model = ArtifactDockModel.empty
        model.currentSessionID = sessionID
        model.currentSessionTitle = pane?.row.drawn.displayTitle ?? ""
        model.artifacts = listed.map(\.artifact)
        model.projectTitlesByArtifactID = Dictionary(listed.map { ($0.artifact.id, $0.projectName) }, uniquingKeysWith: { first, _ in first })
        model.projectColorsByID = Dictionary(listed.map { ($0.artifact.projectID, $0.projectColor) }, uniquingKeysWith: { first, _ in first })
        model.artifactScope = .session
        model.selectedArtifactID = cursor
        model.reloadNonce = reloadNonce
        switch route {
        case .list:
            model.route = .list
            model.displayState = listed.isEmpty ? .empty(sessionID: sessionID) : .viewing(listed[0].artifact)
        case .viewer(let id):
            model.route = .viewer
            model.selectedArtifactID = id
            model.displayState = store.viewerState(for: id)
        }
        return model
    }

    /// The dock's top bar without its back arrow: the list it led to is the panel's own, reached with Esc, and the X is the one way out.
    static func topBar(_ model: ArtifactDockModel) -> DockTopBarModel {
        let dock = DockTopBarModel.make(mode: .artifacts, artifactRoute: model.route, artifactTitle: viewerTitle(model), logAttached: false)
        return DockTopBarModel(back: nil, title: dock.title, showArtifactActions: dock.showArtifactActions, showsLogFilter: dock.showsLogFilter)
    }

    private static func viewerTitle(_ model: ArtifactDockModel) -> String? {
        switch model.displayState {
        case .viewing(let artifact), .missing(let artifact), .unsupported(let artifact):
            let label = artifact.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? nil : label
        case .noCurrentSession, .empty:
            return nil
        }
    }
}

/// Applies the viewer's keys (j and k, the page keys, `gg`, `G`) to the viewer's scroll surface, as the dock does for its own: a web view by
/// script, any other by its scroll view. It finds the surface among its siblings under the panel and does nothing while there is none.
struct DashboardViewerScroller: NSViewRepresentable {
    let request: DashboardPaneScroll?

    func makeNSView(context: Context) -> DashboardViewerScrollerView {
        DashboardViewerScrollerView()
    }

    func updateNSView(_ view: DashboardViewerScrollerView, context: Context) {
        view.apply(request)
    }
}

final class DashboardViewerScrollerView: NSView {
    private static let lineStep: CGFloat = 54
    private static let pageFraction: CGFloat = 0.82
    private var appliedSerial: Int?
    private var seen = false

    func apply(_ request: DashboardPaneScroll?) {
        defer { seen = true }
        guard seen, let request, request.serial != appliedSerial else {
            appliedSerial = request?.serial ?? appliedSerial
            return
        }
        appliedSerial = request.serial
        guard let root = window?.contentView else {
            return
        }
        // The viewer is whatever visible scroll surface stands inside this view's own frame (it is the viewer's background).
        let area = convert(bounds, to: nil)
        let page = max(60, area.height * Self.pageFraction)
        if let webView = Self.first(WKWebView.self, in: root, inside: area) {
            let script: String
            switch request.step {
            case .lines(let count): script = "window.scrollBy(0, \(CGFloat(count) * Self.lineStep));"
            case .pages(let count): script = "window.scrollBy(0, \(CGFloat(count) * page));"
            case .top: script = "window.scrollTo(0, 0);"
            case .bottom: script = "window.scrollTo(0, (document.scrollingElement || document.documentElement).scrollHeight);"
            }
            webView.evaluateJavaScript(script)
            return
        }
        guard let scrollView = Self.first(NSScrollView.self, in: root, inside: area), let documentView = scrollView.documentView else {
            return
        }
        let clip = scrollView.contentView
        let farthest = max(0, documentView.bounds.height - clip.bounds.height)
        let offset: CGFloat
        switch request.step {
        case .lines(let count): offset = clip.bounds.origin.y + CGFloat(count) * Self.lineStep
        case .pages(let count): offset = clip.bounds.origin.y + CGFloat(count) * page
        case .top: offset = 0
        case .bottom: offset = farthest
        }
        WorkerChatMotion.scroll(scrollView, toOffset: min(max(0, offset), farthest), glides: false)
    }

    /// The first visible `T` under `view` whose centre lies in `area` (window coordinates).
    private static func first<T: NSView>(_ type: T.Type, in view: NSView, inside area: NSRect) -> T? {
        if let match = view as? T, !match.isHiddenOrHasHiddenAncestor {
            let centre = NSPoint(x: match.convert(match.bounds, to: nil).midX, y: match.convert(match.bounds, to: nil).midY)
            if area.contains(centre) {
                return match
            }
        }
        for subview in view.subviews {
            if let match = first(type, in: subview, inside: area) {
                return match
            }
        }
        return nil
    }
}
