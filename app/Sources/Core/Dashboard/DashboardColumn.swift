import Foundation

/// The Battle Report's right column, a stack of panels of which one shows at a time: the detail pane or the Artifacts panel. The column can be
/// closed, and what it shows and whether it is open are kept across page opens, as the dock keeps its panels (in memory, app-wide). The state
/// machine is here, so the header's buttons, the chords, Esc and the pane's artifact rows all decide in one place.
///
///     closed ── toggleOpen ──▶ open on the panel it had
///     detail ── toggleArtifacts ──▶ artifacts (list, or the viewer it left)
///     artifacts ── toggleArtifacts ──▶ detail
///     any ── openViewer(id) ──▶ artifacts, viewer(id)   (a click on the pane's Artifacts section)
///     viewer ── stepBack ──▶ list ── stepBack ──▶ detail ── stepBack ──▶ not taken (Esc then returns the keys to the list)
public struct DashboardColumn: Equatable, Sendable {
    public enum Panel: Equatable, Sendable {
        case detail
        case artifacts
    }

    /// Where the Artifacts panel is: its list, or an artifact's viewer.
    public enum Route: Equatable, Sendable {
        case list
        case viewer(String)
    }

    public private(set) var isOpen: Bool
    public private(set) var panel: Panel
    public private(set) var route: Route

    public init(isOpen: Bool = true, panel: Panel = .detail, route: Route = .list) {
        self.isOpen = isOpen
        self.panel = panel
        self.route = route
    }

    /// The column shows the detail pane (the message field is part of it).
    public var showsDetail: Bool { isOpen && panel == .detail }
    /// The column shows the Artifacts panel, its list or an artifact.
    public var showsArtifacts: Bool { isOpen && panel == .artifacts }

    /// The artifact the viewer shows, nil on the list or while the panel does not show.
    public var viewerArtifactID: String? {
        guard showsArtifacts, case .viewer(let id) = route else {
            return nil
        }
        return id
    }

    /// The column's own button: closes an open column and opens a closed one on the panel it had.
    public mutating func toggleOpen() {
        isOpen.toggle()
    }

    /// The Artifacts button and ⇧⌘A: a closed column opens on Artifacts, the detail pane gives way to Artifacts, and Artifacts gives way to the
    /// detail pane. The route is kept, as the dock keeps its open artifact.
    public mutating func toggleArtifacts() {
        guard isOpen else {
            isOpen = true
            panel = .artifacts
            return
        }
        panel = panel == .artifacts ? .detail : .artifacts
    }

    /// A click on a `+N`: the column opens on the Artifacts panel's list, whatever it showed.
    public mutating func showArtifactList() {
        isOpen = true
        panel = .artifacts
        route = .list
    }

    /// A click on a row of the pane's Artifacts section: the column opens on that artifact's viewer.
    public mutating func openViewer(_ artifactID: String) {
        isOpen = true
        panel = .artifacts
        route = .viewer(artifactID)
    }

    /// Esc in the column: the viewer gives way to the list, the list to the detail pane. False when there is nothing to step back from (the
    /// detail pane, or a closed column), which leaves Esc to the page.
    @discardableResult
    public mutating func stepBack() -> Bool {
        guard showsArtifacts else {
            return false
        }
        switch route {
        case .viewer:
            route = .list
        case .list:
            panel = .detail
        }
        return true
    }

    /// The artifact the viewer showed is gone from every session: back to the list.
    public mutating func viewerGone() {
        if case .viewer = route {
            route = .list
        }
    }
}
