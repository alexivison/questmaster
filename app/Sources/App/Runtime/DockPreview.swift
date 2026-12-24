import AppKit
import QuestmasterCore
import SwiftUI
import WebKit

#if DEBUG
extension RenderPreview {
    /// Artifact rows at rest, under the pointer, on the keyboard cursor, and a missing file under the pointer. The
    /// hover look is passed in, as `stateRow` would draw it.
    static func artifactHoverView() -> some View {
        let cases: [(String, RowLook, Bool)] = [
            ("Rest", .rest, false),
            ("Under the pointer", RowLook.rest.underPointer(true), false),
            ("Keyboard cursor", .highlighted, false),
            ("Missing, under the pointer", RowLook.rest.underPointer(true), true),
        ]
        return VStack(spacing: 5) {
            ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
                ArtifactRow(
                    artifact: ArtifactReference(kind: "html", path: "/tmp/\(item.0).html", label: item.0, addedAt: "2026-04-05", missing: item.2),
                    projectTitle: "Example App",
                    projectColor: "orange",
                    look: item.1,
                    marked: false,
                    selectMode: false,
                    onToggle: {},
                    action: {}
                )
            }
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppPalette.artifactListColumn.swiftUI)
    }


    /// The artifact pane as artifacts.svg draws it (480 x 1015): the All tab, a "@project questmaster" chip, eleven
    /// rows with `highlight` the cursor; `suggesting` focuses the filter with its dropdown open; `marked` rows are
    /// in the delete selection and `missing` ones lost their file; `empty` shows the Session tab, or the All tab (`allTab`),
    /// with nothing in it, or the viewer (`viewer`) with no artifact to show.
    @MainActor
    static func artifactPaneView(
        highlight: Int?,
        focused: Bool = true,
        suggesting: Bool = false,
        marked: Set<Int> = [],
        missing: Set<Int> = [],
        empty: Bool = false,
        allTab: Bool = false,
        session: Bool = false,
        viewer: Bool = false
    ) -> NSView {
        let artifacts = (0..<11).map { index in
            ArtifactReference(
                kind: "html",
                path: "/tmp/artifact-\(index).html",
                label: "Tracker rearrangement renderes and SVG diffs",
                addedAt: "2026-04-05",
                missing: missing.contains(index)
            )
        }
        let suggestions = [
            ArtifactFilterSuggestion(mode: .command, kind: .project, value: "project", title: "@project:", detail: "filter", tokenTitle: ""),
            ArtifactFilterSuggestion(mode: .command, kind: .type, value: "type", title: "@type:", detail: "filter", tokenTitle: ""),
        ]
        let scope: ArtifactScope = session || (empty && !allTab) ? .session : .all
        let model = ArtifactDockModel(
            currentSessionTitle: "preview",
            currentSessionID: "preview",
            artifacts: empty ? [] : artifacts,
            projectTitlesByArtifactID: Dictionary(uniqueKeysWithValues: artifacts.map { ($0.id, "questmaster") }),
            artifactScope: scope,
            selectedArtifactID: highlight.map { artifacts[$0].id },
            selectedArtifactIDs: Set(marked.map { artifacts[$0].id }),
            route: viewer ? .viewer : .list,
            displayState: empty ? .empty(sessionID: "preview") : .viewing(artifacts[0]),
            artifactFilterTokens: empty ? [] : [ArtifactFilterToken(kind: .project, value: "questmaster", title: "questmaster")],
            filterSuggestions: suggesting ? suggestions : [],
            selectedFilterSuggestionID: suggesting ? suggestions[0].id : nil,
            filterSuggestionsVisible: suggesting
        )
        let body = NSHostingView(rootView: ArtifactDockView(
            model: model,
            onSelectArtifact: { _ in },
            onToggleArtifact: { _ in },
            onSetScope: { _ in },
            onSetFilterQuery: { _ in },
            onRemoveFilterToken: { _ in },
            onSelectFilterSuggestion: { _ in },
            onFilterCommand: { _ in false },
            onFilterEndEditing: {},
            onOpenExternal: { _ in },
            areaFocused: focused,
            previewFilterFocused: suggesting
        ))
        guard viewer else {
            return DockShellView(body: body)
        }
        return DockShellView(body: body, model: DockChromeModel(topBar: .make(mode: .artifacts, artifactRoute: .viewer, artifactTitle: nil, logAttached: false)))
    }

    enum DockBarFixture { case viewer, workerChat, workerChatEmpty }

    /// The dock's top bar over its content: an open artifact ("Quest log mock") in the viewer, or the worker chat feed.
    @MainActor
    static func dockBarView(_ fixture: DockBarFixture) -> NSView {
        switch fixture {
        case .viewer:
            let model = DockChromeModel(topBar: .make(mode: .artifacts, artifactRoute: .viewer, artifactTitle: "Quest log mock", logAttached: false))
            return DockShellView(body: NSHostingView(rootView: artifactViewerView(lightDocument: false)), model: model)
        case .workerChat:
            return PreviewSamples.workerLogDock(body: workerChatView())
        case .workerChatEmpty:
            // A master whose workers' logs were read and had nothing in them.
            let store = PreviewSamples.attachedLogStore([], entries: [])
            return PreviewSamples.workerLogDock(body: WorkerChatDockView(store: store, areaFocused: true).background(AppPalette.panel.swiftUI))
        }
    }

    /// One pull request for the watcher fixtures: its numbers and state, the workers (`w1`...`w6`) watching it, and the
    /// author the backend sends (nil for the viewer's own pull request).
    private struct WatcherFixture {
        let number: Int
        let title: String
        let state: String
        let draft: Bool
        let review: String
        let ci: String
        let additions: Int
        let deletions: Int
        let watchers: [String]
        var author: String? = "example-author"
        var stale = false
        var conflicts = false
        /// Watched but not polled yet: the row carries no status.
        var loading = false
    }

    /// The six rows of `Session Detail Dock.svg` in its order, each in the state the design draws, with the watchers the
    /// mock shows (none, one, six with a count of two, one, one, one) and the author it draws on each.
    @MainActor
    static func watcherDesignRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12312, title: "fix(example): Keep the selected row in view while the list is sorted", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 1250, deletions: 540, watchers: []),
            WatcherFixture(number: 12312, title: "fix(example): Keep the selected row in view while the list is sorted", state: "open", draft: true, review: "none", ci: "none", additions: 1250, deletions: 540, watchers: ["w1"]),
            WatcherFixture(number: 12313, title: "fix(example): Update dependency versions for stability", state: "open", draft: true, review: "approved", ci: "none", additions: 980, deletions: 320, watchers: ["w2", "w1", "w5", "w6", "w3", "w4"]),
            WatcherFixture(number: 12314, title: "feat(example): Introduce new logging features", state: "merged", draft: false, review: "review_required", ci: "pending", additions: 760, deletions: 200, watchers: ["w3"]),
            WatcherFixture(number: 12315, title: "fix(example): Resolve memory leak issue", state: "closed", draft: false, review: "approved", ci: "success", additions: 1400, deletions: 600, watchers: ["w2"]),
            WatcherFixture(number: 12316, title: "chore(example): Refactor codebase for better readability", state: "closed", draft: false, review: "changes_requested", ci: "none", additions: 500, deletions: 150, watchers: ["w4"]),
        ])
    }

    /// Rows watched by none, one, two, four and six workers, with and without an author: the counts a row can show.
    @MainActor
    static func watcherCountRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12320, title: "fix(example): Add retry to the sync job", state: "open", draft: false, review: "none", ci: "none", additions: 120, deletions: 30, watchers: []),
            WatcherFixture(number: 12321, title: "fix(example): Tighten the cache key", state: "open", draft: false, review: "review_required", ci: "success", additions: 240, deletions: 80, watchers: ["w1"]),
            WatcherFixture(number: 12322, title: "feat(example): Add the export button", state: "open", draft: true, review: "approved", ci: "pending", additions: 410, deletions: 25, watchers: ["w1", "w2"], author: nil),
            WatcherFixture(number: 12323, title: "fix(example): Keep the session list in order", state: "merged", draft: false, review: "approved", ci: "success", additions: 66, deletions: 12, watchers: ["w1", "w2", "w3", "w4"]),
            WatcherFixture(number: 12324, title: "chore(example): Split the watcher module", state: "closed", draft: false, review: "changes_requested", ci: "failure", additions: 900, deletions: 640, watchers: ["w1", "w2", "w3", "w4", "w5", "w6"]),
        ])
    }

    /// Each review state the row's glyph draws: approved, commented (with a stack, with none), waiting, changes requested,
    /// and a stale commented row, which takes its look's icon colour instead of the bubble's grey.
    @MainActor
    static func watcherReviewRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12330, title: "fix(example): Approved and merged next", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"]),
            WatcherFixture(number: 12331, title: "fix(example): Reviewer left comments", state: "open", draft: false, review: "commented", ci: "success", additions: 88, deletions: 31, watchers: ["w2", "w3"]),
            WatcherFixture(number: 12332, title: "fix(example): Commented on by someone outside the team", state: "open", draft: false, review: "commented", ci: "none", additions: 14, deletions: 2, watchers: [], author: nil),
            WatcherFixture(number: 12333, title: "fix(example): Waiting for a review", state: "open", draft: false, review: "review_required", ci: "pending", additions: 300, deletions: 40, watchers: ["w4"]),
            WatcherFixture(number: 12334, title: "fix(example): Changes requested", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 210, deletions: 70, watchers: ["w5"]),
            WatcherFixture(number: 12335, title: "fix(example): Stale commented review", state: "open", draft: false, review: "commented", ci: "none", additions: 36, deletions: 4, watchers: ["w6"], stale: true),
        ])
    }

    /// An open and a draft PR with merge conflicts beside a closed one, so the conflict ring and the closed glyph compare.
    @MainActor
    static func watcherConflictRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12350, title: "fix(example): Open, no conflicts", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"]),
            WatcherFixture(number: 12351, title: "fix(example): Open with merge conflicts", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"], conflicts: true),
            WatcherFixture(number: 12352, title: "fix(example): Draft with merge conflicts", state: "open", draft: true, review: "review_required", ci: "pending", additions: 14, deletions: 2, watchers: ["w2"], conflicts: true),
            WatcherFixture(number: 12353, title: "fix(example): Conflicts and changes requested", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 210, deletions: 70, watchers: ["w3"], conflicts: true),
            WatcherFixture(number: 12354, title: "fix(example): Closed without merging", state: "closed", draft: false, review: "changes_requested", ci: "failure", additions: 88, deletions: 31, watchers: ["w4"]),
        ])
    }

    /// A just-watched PR the daemon hasn't polled yet, one with one watcher and one with several, under a loaded row.
    @MainActor
    static func watcherLoadingRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12360, title: "", state: "open", draft: false, review: "none", ci: "none", additions: 0, deletions: 0, watchers: ["w1"], loading: true),
            WatcherFixture(number: 12361, title: "", state: "open", draft: false, review: "none", ci: "none", additions: 0, deletions: 0, watchers: ["w2", "w3"], loading: true),
            WatcherFixture(number: 12362, title: "fix(example): Already polled", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w4"]),
        ])
    }

    /// A row whose author and watcher title are both too long for the panel: the author truncates last, the title first.
    @MainActor
    static func watcherSqueezeRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 12340, title: "fix(example): Keep the counters readable when the row is narrow", state: "open", draft: false, review: "commented", ci: "success", additions: 1250, deletions: 540, watchers: ["w1"], author: "example-author-with-a-long-login"),
        ])
    }

    /// The fixtures as rows of a master with six workers. Each row is made alone, so the store's sort can't reorder them.
    @MainActor
    private static func watcherRows(_ fixtures: [WatcherFixture]) -> [PullRequestDisplayRow] {
        let sessions = [
            TrackerSession(id: "m", title: "Ship watcher", repoName: "Repo", agent: "claude", role: "master"),
            PreviewSamples.logWorker("w1", "Implement ABC-123", agent: "codex"),
            PreviewSamples.logWorker("w2", "Fix UI Bug", agent: "claude"),
            PreviewSamples.logWorker("w3", "Review API", agent: "codex"),
            PreviewSamples.logWorker("w4", "Update Docs", agent: "codex"),
            PreviewSamples.logWorker("w5", "Refactor logs", agent: "claude"),
            PreviewSamples.logWorker("w6", "Write tests", agent: "claude"),
        ]
        return fixtures.map { fixture -> PullRequestDisplayRow in
            var status: [String: Any] = [
                "title": fixture.title, "url": "https://github.com/owner/repo/pull/\(fixture.number)", "state": fixture.state, "draft": fixture.draft,
                "review": fixture.review, "ci": fixture.ci, "additions": fixture.additions, "deletions": fixture.deletions, "stale": fixture.stale, "conflicts": fixture.conflicts,
            ]
            status["author"] = fixture.author
            let row = PreviewSamples.pullRequest(
                fixture.number, host: "github.com", key: "github.com/owner/repo#\(fixture.number)-\(fixture.state)-\(fixture.draft)",
                owner: "Owner", repo: "Repo", watchers: fixture.watchers.map { ["session_id": $0, "added_at": "2026-10-20T00:00:00Z"] },
                status: fixture.loading ? nil : status
            )
            return PreviewSamples.displayRow(row, selectedSessionID: "m", sessions: sessions)
        }
    }

    /// The design's rows at the panel's list width (480), `highlight` (an index) on the cursor, for diffing against the SVG.
    @MainActor
    static func watcherRowsView(highlight: Int?, rows: [PullRequestDisplayRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                WatcherRow(
                    row: row,
                    look: row.look(isCursor: index == highlight, areaFocused: true),
                    action: {}
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// `pr-item-v2.png`'s two rows, 642 wide and 10 apart on a 686 x 156 artboard: a master's own PR at rest and the same PR
    /// with the cursor, which keeps its CI label and bubble.
    @MainActor
    static func pullRequestItemView() -> some View {
        let sessions = [
            PreviewSamples.logMaster,
            PreviewSamples.logWorker("w", "worker-name", agent: "codex"),
        ]
        let row = PreviewSamples.pullRequest(
            12312, host: "github.com", owner: "Owner", repo: "Repo", watchers: [["session_id": "w", "added_at": "2026-10-20T00:00:00Z"]],
            status: [
                "title": "fix(example): Keep the selected row in view while the list is sorted - #12312", "url": "https://github.com/owner/repo/pull/12312",
                "state": "open", "draft": false, "review": "approved", "ci": "none", "additions": 1250, "deletions": 540, "comments": 20, "stale": false,
            ]
        )
        let display = PreviewSamples.displayRow(row, selectedSessionID: "m", sessions: sessions)
        func item(highlighted: Bool) -> some View {
            WatcherRow(row: display, look: display.look(isCursor: highlighted, areaFocused: true), action: {})
                .frame(width: 642 + 2 * Space.section)
        }
        return ZStack(alignment: .topLeading) {
            item(highlighted: false).offset(x: 22 - Space.section, y: 32)
            item(highlighted: true).offset(x: 22 - Space.section, y: 87)
        }
        .frame(width: 686, height: 156, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    enum WatcherPanelState { case design, empty, notice }

    /// The panel's content over the dock's panel fill: the design's rows with the second on the cursor, the empty state, or a
    /// notice under the first rows.
    @MainActor
    private static func watcherContent(_ state: WatcherPanelState, focused: Bool = true) -> some View {
        let rows = watcherDesignRows()
        return WatcherList(
            rows: state == .empty ? [] : rows,
            cursorKey: rows[1].pullRequest.key,
            isUnwatched: state == .empty,
            readNotice: state == .notice ? "Couldn't refresh pull requests" : nil,
            areaFocused: focused,
            onOpenRow: { _ in }
        )
        .background(AppPalette.panel.swiftUI)
    }

    /// The Watcher panel on its own, 480 x 300 at the Session Detail Dock's offset in its 482 x 305 canvas.
    @MainActor
    static func watcherPanelView(state: WatcherPanelState = .design, isRefreshing: @escaping () -> Bool = { false }) -> NSView {
        let panel = DockShellView(
            body: NSHostingView(rootView: watcherContent(state)),
            model: DockChromeModel(topBar: .watcher, isRefreshing: isRefreshing)
        )
        panel.frame = NSRect(x: 1, y: 5, width: 480, height: 300)
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: 482, height: 305))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = AppPalette.window.cgColor
        canvas.addSubview(panel)
        return canvas
    }

    enum DockSplitBottom { case artifacts, workerChat, workerLog(menuOpen: Bool = true, workers: Int = 4, cursor: Int = WorkerLogAction.allCases.count) }

    /// The dock column as the shell lays it out, 20 in from a window-coloured canvas's edges: Watcher (unless
    /// `top` is false) over the artifact list or the worker chat (unless `bottom` is nil), `focus` giving one panel the keys.
    @MainActor
    static func dockSplitView(bottom: DockSplitBottom?, top: Bool = true, focus: DockPanel?) -> NSView {
        dockSplitCanvas(bottom: bottom, top: top, focus: focus).canvas
    }

    @MainActor
    private static func dockSplitCanvas(bottom: DockSplitBottom?, top: Bool = true, focus: DockPanel?) -> (canvas: NSView, column: DockColumnView) {
        let topShell = DockShellView(
            body: NSHostingView(rootView: watcherContent(.design, focused: focus == .top)),
            model: DockChromeModel(topBar: .watcher)
        )
        let bottomShell: DockShellView
        switch bottom {
        case .workerChat:
            bottomShell = PreviewSamples.workerLogDock(body: workerChatView())
        case .workerLog(let menuOpen, let workers, let cursor):
            bottomShell = workerLogDockView(menuOpen: menuOpen, workers: workers, cursor: cursor)
        case .artifacts, nil:
            bottomShell = DockShellView(
                body: NSHostingView(rootView: artifactListView(focused: focus == .bottom)),
                model: DockChromeModel(topBar: .make(mode: .artifacts, artifactRoute: .list, artifactTitle: nil, logAttached: false))
            )
        }
        topShell.setFocused(focus == .top)
        bottomShell.setFocused(focus == .bottom)
        let column = DockColumnView(top: topShell, bottom: bottomShell)
        column.setPanels(DockPanels(top: top, bottom: bottom != nil))
        column.frame = NSRect(x: 20, y: 20, width: DockWidthPreference.panelWidth, height: 860)
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: DockWidthPreference.panelWidth + 2 * Space.section, height: 900))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = AppPalette.window.cgColor
        canvas.addSubview(column)
        return (canvas, column)
    }

    /// The Watcher title bar at rest and while a refresh spins its mark: the presentation layers sampled over one
    /// turn of the spinner (the offscreen snapshot can't see Core Animation's own animation), as a contact sheet in slow
    /// motion and a GIF at real speed. Only runs when RENDER_ONLY names `watcher-refresh-spinner`.
    @MainActor
    static func recordRefreshSpinner(to dir: String) {
        let environment = ProcessInfo.processInfo.environment
        guard PreviewSamples.renderOnlyLists("watcher-refresh-spinner") else {
            return
        }
        let scale = CGFloat(Int(environment["RENDER_SCALE"] ?? "") ?? 4)
        warmUpFirstWindow()
        let store = PullRequestStore()
        let session = TrackerSession(id: "qm-a", title: "Alpha", repoName: "Alpha", role: "master", pullRequestsRev: "1")
        _ = store.sync(selectedSessionID: "qm-a", sessions: [session], isVisible: true)
        let size = CGSize(width: 482, height: 305)
        let canvas = watcherPanelView(isRefreshing: { store.isRefreshing })
        canvas.frame = NSRect(origin: .zero, size: size)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = canvas
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        // The title and the mark beside it, from the top left.
        let header = CGRect(x: 121, y: 5, width: 240, height: 40)
        RingPreview.write(captureLayers(of: canvas, scale: scale, rect: header), to: "\(dir)/watcher-header-rest.png")

        _ = store.handle(.refresh)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let sheetFrames = 12
        let began = Date()
        var sheet: [CGImage] = []
        for index in 0..<sheetFrames {
            RunLoop.current.run(until: began.addingTimeInterval(Double(index) * WorkingSpinner.period / Double(sheetFrames)))
            if let frame = captureLayers(of: canvas, scale: scale, rect: header) {
                sheet.append(frame)
            }
        }
        RingPreview.write(captureLayers(of: canvas, scale: scale), to: "\(dir)/watcher-panel-refreshing.png")
        RingPreview.write(contactSheet(sheet, columns: 3, background: AppPalette.window.cgColor), to: "\(dir)/watcher-header-spinning-frames.png")

        let gifFrames = Int(WorkingSpinner.period / 0.04)
        let gifBegan = Date()
        var gif: [CGImage] = []
        for index in 0..<gifFrames {
            RunLoop.current.run(until: gifBegan.addingTimeInterval(Double(index) * 0.04))
            if let frame = captureLayers(of: canvas, scale: 2, rect: header) {
                gif.append(frame)
            }
        }
        RingPreview.writeGIF(gif, to: "\(dir)/watcher-header-spinning.gif")
        window.orderOut(nil)
    }

    /// `frames` in a grid, a few pixels apart on `background`.
    private static func contactSheet(_ frames: [CGImage], columns: Int, background: CGColor) -> CGImage? {
        guard let first = frames.first else {
            return nil
        }
        let gap = 8
        let rows = (frames.count + columns - 1) / columns
        let width = columns * first.width + (columns + 1) * gap
        let height = rows * first.height + (rows + 1) * gap
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, frame) in frames.enumerated() {
            let column = index % columns
            let row = index / columns
            let x = gap + column * (first.width + gap)
            let y = height - (gap + (row + 1) * first.height + row * gap)
            context.draw(frame, in: CGRect(x: x, y: y, width: first.width, height: first.height))
        }
        return context.makeImage()
    }

    /// The dock alone on the window colour, with or without keyboard focus, for its frame.
    @MainActor
    static func dockFrameView(focused: Bool) -> NSView {
        let dock = DockShellView(body: SwiftUIDockPane(store: trackerPreviewStore(), workerChatStore: WorkerChatStore(), newQuestPresenter: NewQuestSheetPresenter(), settingsPresenter: SettingsSheetPresenter()))
        dock.setFocused(focused)
        dock.frame = NSRect(x: 20, y: 20, width: 344, height: 400)
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        container.addSubview(dock)
        return container
    }

    static func dockTopBarView(route: ArtifactDockRoute) -> some View {
        let model = DockChromeModel(topBar: .make(
            mode: .artifacts,
            artifactRoute: route,
            artifactTitle: "Fantasy chrome followup",
            logAttached: false
        ))
        return DockTopBar(
            model: model,
            onBack: { _ in },
            onCopyArtifactPath: {},
            onRefreshArtifact: {},
            onToggleLogFilter: {},
            onToggleFullTranscript: {},
            onDismissLogFilter: {},
            onHideDock: {}
        )
        .background(AppPalette.panel.swiftUI)
    }

    static func artifactListView(selectMode: Bool = false, showFilter: Bool = false, suggesting: Bool = false, focused: Bool = true) -> some View {
        let artifacts = [
            ArtifactReference(
                kind: "html",
                path: "/tmp/a.html",
                label: "Quarterly Report — Sample Artifact",
                addedAt: "2026-07-14"
            ),
            ArtifactReference(
                kind: "html",
                path: "/tmp/b.html",
                label: "Release Checklist — Sample Artifact",
                addedAt: "2026-07-14"
            ),
        ]
        let suggestions = [
            ArtifactFilterSuggestion(mode: .command, kind: .project, value: "", title: "@project:", detail: "project", tokenTitle: ""),
            ArtifactFilterSuggestion(mode: .command, kind: .type, value: "", title: "@type:", detail: "type", tokenTitle: ""),
        ]
        let model = ArtifactDockModel(
            currentSessionTitle: "preview",
            currentSessionID: "preview",
            artifacts: artifacts,
            artifactScope: showFilter ? .all : .session,
            selectedArtifactID: artifacts.first?.id,
            selectedArtifactIDs: selectMode ? Set([artifacts[1].id]) : [],
            route: .list,
            displayState: .viewing(artifacts[0]),
            artifactFilterQuery: suggesting ? "@" : "",
            filterSuggestions: suggesting ? suggestions : [],
            selectedFilterSuggestionID: suggesting ? suggestions[1].id : nil,
            filterSuggestionsVisible: suggesting
        )
        return ArtifactDockView(
            model: model,
            onSelectArtifact: { _ in },
            onToggleArtifact: { _ in },
            onSetScope: { _ in },
            onSetFilterQuery: { _ in },
            onRemoveFilterToken: { _ in },
            onSelectFilterSuggestion: { _ in },
            onFilterCommand: { _ in false },
            onFilterEndEditing: {},
            onOpenExternal: { _ in },
            areaFocused: focused,
            previewFilterFocused: suggesting
        )
    }

    static func artifactViewerView(lightDocument: Bool) -> some View {
        let artifact = previewHTMLArtifact(lightDocument: lightDocument)
        let model = ArtifactDockModel(
            currentSessionTitle: "preview",
            currentSessionID: "preview",
            artifacts: [artifact],
            artifactScope: .session,
            selectedArtifactID: artifact.id,
            route: .viewer,
            displayState: .viewing(artifact)
        )
        return ArtifactDockView(
            model: model,
            onSelectArtifact: { _ in },
            onToggleArtifact: { _ in },
            onSetScope: { _ in },
            onSetFilterQuery: { _ in },
            onRemoveFilterToken: { _ in },
            onSelectFilterSuggestion: { _ in },
            onFilterCommand: { _ in false },
            onFilterEndEditing: {},
            onOpenExternal: { _ in },
            areaFocused: true
        )
    }

    /// A blocker that fails to compile, so the viewer shows its "Page not loaded" pane. WebKit answers later, not inline.
    struct FailingRuleListCompiler: ArtifactRuleListCompiling {
        func compileRuleList(identifier: String, encodedRules: String, completion: @escaping (WKContentRuleList?, Error?) -> Void) {
            DispatchQueue.main.async {
                completion(nil, NSError(domain: "RenderPreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "content rule list failed to compile"]))
            }
        }
    }

    static func previewHTMLArtifact(lightDocument: Bool) -> ArtifactReference {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("questmaster-render-preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = lightDocument ? "light-artifact.html" : "dark-artifact.html"
        let url = directory.appendingPathComponent(filename)
        let colors = lightDocument ? ("#f7f0de", "#302820") : ("#252a31", "#c4d0dc")
        let document = """
        <!doctype html><html><head><style>
        body { margin: 0; padding: 20px; background: \(colors.0); color: \(colors.1); font: 15px -apple-system; }
        h1 { font-family: Georgia, serif; } code { font-family: ui-monospace; }
        </style></head><body><h1>Fantasy chrome followup</h1><p>Preview document chrome must remain separate from this artifact.</p><code>questmaster render preview</code></body></html>
        """
        try? document.write(to: url, atomically: true, encoding: .utf8)
        return ArtifactReference(kind: "html", path: url.path, label: "Preview artifact", addedAt: "")
    }
}
#endif
