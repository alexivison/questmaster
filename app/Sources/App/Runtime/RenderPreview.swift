import AppKit
import QuestmasterCore
import SwiftUI

/// Dev-only: renders real production views off-screen to PNGs so layout fixes
/// can be pixel-checked without a running GUI session. Not for shipping —
/// gated behind DEBUG.
#if DEBUG
enum RenderPreview {
    @MainActor
    static func runIfRequested() -> Bool {
        guard let flagIndex = CommandLine.arguments.firstIndex(of: "--render-preview") else {
            return false
        }
        let outputDir = CommandLine.arguments.count > flagIndex + 1
            ? CommandLine.arguments[flagIndex + 1]
            : NSTemporaryDirectory()
        // The previews read sprite frames at once, without waiting on the background queue.
        TrackerAvatarSprites.decodesOnDemandForTesting = true

        // RENDER_ONLY=dashboard-limits-normal,... (each file stem), RENDER_SCALE=2: the sidebar's Limits section in each of its states.
        if PreviewSamples.renderOnlyMentions("dashboard-limits") {
            renderDashboardLimits(to: outputDir) { render($0, size: $1, to: $2) }
            return true
        }
        // RENDER_ONLY=dashboard-motion: one height change of the list, frame by frame (dashboard-motion-NN.png), the times on stdout.
        if PreviewSamples.renderOnlyMentions("dashboard-motion") {
            print("dashboard-motion frames at ms: \(recordDashboardHeightChange(to: outputDir))")
            return true
        }

        // RENDER_ONLY=display-colors, RENDER_SCALE=2: every display colour (base, bright, dark) on the window background.
        if PreviewSamples.renderOnlyMentions("display-colors") {
            render(displayColorSheetView(), size: displayColorSheetSize, to: "\(outputDir)/display-colors.png")
            return true
        }

        // The collapsed Battle Report card (`DashboardCardForm.collapsed`) with the v2 design's content, at the design's 1200, with the marks asked for; the same card expanded;
        // and the v2 page's list. RENDER_SCALE=1 (the design's PNGs are 1x); RENDER_ONLY takes each file stem, `collapsed-card` among them.
        if PreviewSamples.renderOnlyMentions("collapsed-") {
            let size = CGSize(width: 1200, height: 1)
            render(collapsedDesignCardView(), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card.png")
            render(collapsedDesignCardView(form: .expanded), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-expanded.png")
            render(collapsedDesignCardView(lit: true), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-lit.png")
            render(collapsedDesignCardView(hovered: "qm-12345678-w2"), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-hovered-item.png")
            render(collapsedDesignCardView(cursor: "qm-12345678-w7", shown: "qm-12345678-w3"), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-cursor-item.png")
            render(collapsedDesignCardView(cursor: "qm-12345678"), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-cursor-master.png")
            render(collapsedDesignCardView(hovered: "qm-12345678"), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-hovered-master.png")
            render(collapsedDesignCardView(artifacts: 6), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-artifacts.png")
            for (workers, pulls) in [(0, 0), (0, 2), (1, 3), (2, 5), (3, 0)] {
                render(collapsedDesignCardView(workers: workers, pulls: pulls), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-w\(workers)-p\(pulls).png")
            }
            // Nothing for the right column: the workers take the card's width, in both forms.
            for form in DashboardCardForm.allCases {
                render(collapsedDesignCardView(form: form, workers: 7, pulls: 0), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-alone-\(form.rawValue).png")
            }
            render(collapsedDesignCardView(content: []), size: size, autoHeight: true, to: "\(outputDir)/collapsed-card-content-hidden.png")
            let page = CGSize(width: 1022, height: 900)
            render(collapsedDesignListView(), size: page, to: "\(outputDir)/collapsed-list.png")
            render(collapsedDesignListView(form: .expanded), size: page, to: "\(outputDir)/collapsed-list-expanded.png")
            // One card switched by itself (the second), in an expanded list and in a collapsed one.
            render(collapsedDesignListView(form: .expanded, switched: [1]), size: page, to: "\(outputDir)/collapsed-list-one-collapsed.png")
            render(collapsedDesignListView(switched: [1]), size: page, to: "\(outputDir)/collapsed-list-one-expanded.png")
            // Narrow lists: without the right column (the master's chips stand in), and too narrow for the bubble beside the block.
            for width in [700.0, 500.0] {
                render(
                    collapsedDesignCardView(listWidth: width), size: CGSize(width: width, height: 1), autoHeight: true,
                    to: "\(outputDir)/collapsed-card-narrow-\(Int(width)).png"
                )
            }
            return true
        }
        // The expanded v2 card (`Property 1=List Item`, `Dashboard View`) and its worker row (`Type=Worker v2`), at the designs' widths, a short message's
        // bubble and a done worker (no run time). RENDER_ONLY=v2-card,... (each file stem), RENDER_SCALE=1.
        if PreviewSamples.renderOnlyMentions("v2-") {
            func card(_ name: String, _ view: some View, width: CGFloat) {
                render(view, size: CGSize(width: width, height: 1), autoHeight: true, to: "\(outputDir)/\(name).png")
            }
            card("v2-card", expandedDesignCardView(workers: 0, listWidth: 1200), width: 1200)
            card("v2-card-workers", expandedDesignCardView(workers: 3, listWidth: 1022, lit: true), width: 1022)
            card("v2-card-short-message", expandedDesignCardView(workers: 1, listWidth: 1022, message: "Done, the PR is up.", idle: [1]), width: 1022)
            // Workers on a card with no column, and a lone one beside it: the rows share the room among the workers there.
            card("v2-card-lone", expandedDesignCardView(workers: 1, listWidth: 1022, pulls: 0, artifacts: 0), width: 1022)
            card("v2-card-lone-column", expandedDesignCardView(workers: 1, listWidth: 1022), width: 1022)
            card("v2-card-pair", expandedDesignCardView(workers: 2, listWidth: 1022, pulls: 0, artifacts: 0), width: 1022)
            card("v2-card-four", expandedDesignCardView(workers: 4, listWidth: 1022, pulls: 0, artifacts: 0), width: 1022)
            card("v2-worker-row", expandedDesignWorkerRowView(listWidth: 1200), width: 1200)
            card("v2-card-collapsed", expandedDesignCardView(workers: 0, listWidth: 1200, form: .collapsed, artifacts: 0), width: 1200)
            render(expandedDesignListView(), size: CGSize(width: 1022, height: 900), to: "\(outputDir)/v2-list.png")
            return true
        }
        // The group card in each of the design `List Item`'s states, a narrow list, and the master's and a worker's marks.
        // RENDER_ONLY=dashboard-card-nothing,... (each file stem), RENDER_SCALE=2.
        if PreviewSamples.renderOnlyMentions("dashboard-card") {
            for state in DashboardCardState.allCases {
                render(dashboardCardView(state), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-\(state.fileStem).png")
            }
            render(dashboardCardView(.fourWorkers, listWidth: 700), size: CGSize(width: 700, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-narrow.png")
            render(dashboardCardView(.fourWorkers, lit: false), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-unlit.png")
            render(dashboardCardView(.twoWorkers, lit: false, hovered: "qm-12345678"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-master-hovered.png")
            render(dashboardCardView(.twoWorkers, lit: false, cursor: "qm-12345678"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-master-cursor.png")
            render(dashboardCardView(.twoWorkers, cursor: "qm-12345678", shown: "qm-12345678"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-master-shown-cursor.png")
            render(dashboardCardView(.twoWorkers, hovered: "qm-12345678-w1"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-worker-hovered.png")
            render(dashboardCardView(.twoWorkers, cursor: "qm-12345678-w2", shown: "qm-12345678-w1"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-worker-cursor.png")
            // The last worker's frame outlined (the cursor), on the lit card and the unlit one: the room under it against the room at its sides.
            render(dashboardCardView(.fourWorkers, cursor: "qm-12345678-w4", shown: "qm-12345678-w1"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-last-worker-cursor.png")
            render(dashboardCardView(.fourWorkers, lit: false, cursor: "qm-12345678-w4"), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-card-last-worker-cursor-unlit.png")
            return true
        }
        // The right column's one x across cards with and without workers or anything to list, and the workers' rows stopping before it.
        // RENDER_ONLY=dashboard-colalign, RENDER_SCALE=2.
        if PreviewSamples.renderOnlyMentions("dashboard-colalign") {
            // (stem, workers, pull requests, artifacts, list width)
            for (name, workers, pulls, artifacts, width) in [
                ("w1-nocol", 1, 0, 0, 1122), ("w1-col", 1, 3, 0, 1122), ("w1-nocol-w1002", 1, 0, 0, 1002), ("w1-col-w1002", 1, 3, 0, 1002),
                ("w2-both", 2, 3, 7, 1122), ("none-both", 0, 3, 7, 1122),
                ("w2-both-w1002", 2, 3, 7, 1002), ("none-both-w1002", 0, 3, 7, 1002),
                ("w2-both-w800", 2, 3, 7, 800), ("none-both-w800", 0, 3, 7, 800), ("w1-nocol-w800", 1, 0, 0, 800),
                ("none-prs", 0, 5, 0, 1122), ("none-prs-w1002", 0, 5, 0, 1002), ("none-prs-w800", 0, 5, 0, 800),
            ] {
                render(
                    dashboardCardView(workers: workers, pulls: pulls, artifacts: artifacts, listWidth: CGFloat(width)), size: CGSize(width: width, height: 1),
                    autoHeight: true, to: "\(outputDir)/dashboard-colalign-\(name).png"
                )
            }
            return true
        }
        // The column's artifact lines and their cap: cards with and without workers and pull requests, a hovered `+N`, and several list widths.
        // 1122 and 1002 lists. RENDER_ONLY=dashboard-artcap, RENDER_SCALE=2. Each stem is `<workers>-<artifacts>[-nopr][-more]-w<list width>`.
        if PreviewSamples.renderOnlyMentions("dashboard-artcap") {
            // (name, workers, pull requests, artifacts, hovered +N, list width)
            let cases: [(String, Int, Int, Int, Bool, Int)] = [
                ("none-3", 0, 3, 3, false, 1122), ("none-3-nopr", 0, 0, 3, false, 1122),
                ("none-8", 0, 3, 8, false, 1122), ("none-8-nopr", 0, 0, 8, false, 1122),
                ("none-11", 0, 3, 11, false, 1122), ("none-11-nopr", 0, 0, 11, false, 1122),
                ("none-11-more", 0, 3, 11, true, 1122), ("none-11-nopr-more", 0, 0, 11, true, 1122),
                ("none-8-w1002", 0, 3, 8, false, 1002), ("none-11-w1002", 0, 3, 11, false, 1002),
                ("none-11-nopr-w1002", 0, 0, 11, false, 1002), ("none-11-w800", 0, 3, 11, false, 800),
                ("workers-4", 2, 3, 4, false, 1122), ("workers-7", 2, 3, 7, false, 1122), ("workers-7-more", 2, 3, 7, true, 1122),
                ("workers-7-nopr", 2, 0, 7, false, 1122), ("workers-7-w1002", 2, 3, 7, false, 1002),
                // Lone and few artifacts and pull requests.
                ("none-1-nopr", 0, 0, 1, false, 1122), ("none-2-nopr", 0, 0, 2, false, 1122), ("none-5-nopr", 0, 0, 5, false, 1122),
                ("none-1", 0, 3, 1, false, 1122), ("none-2", 0, 3, 2, false, 1122), ("none-5", 0, 3, 5, false, 1122),
                ("none-1-nopr-w1002", 0, 0, 1, false, 1002), ("none-3-nopr-w1002", 0, 0, 3, false, 1002),
                ("pr-1", 0, 1, 0, false, 1122), ("pr-3", 0, 3, 0, false, 1122),
            ]
            for (name, workers, pulls, artifacts, more, width) in cases {
                render(
                    dashboardCardView(workers: workers, pulls: pulls, artifacts: artifacts, listWidth: CGFloat(width), hoveredMore: more),
                    size: CGSize(width: width, height: 1), autoHeight: true, to: "\(outputDir)/dashboard-artcap-\(name).png"
                )
            }
            return true
        }
        // The pane's chat live entry: a thinking text with Pondering..., the same text with Scrying..., and Scrying... alone. RENDER_ONLY=dashboard-live-pondering,dashboard-live-scrying,dashboard-live-scrying-silent (each file stem), RENDER_SCALE=2.
        if PreviewSamples.renderOnlyMentions("dashboard-live") {
            let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1800)
            for (name, turn) in [("pondering", DashboardPreviewTurn.running), ("scrying", .scrying), ("scrying-silent", .silentScrying)] {
                render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: turn, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-live-\(name).png")
            }
            return true
        }
        // The pane's keyboard cursor on a pull request, the +N, an artifact and the message field; and the page with an artifact open (the wide column) beside
        // the same page with none. RENDER_ONLY=dashboard-dock-keys, RENDER_SCALE=2.
        if PreviewSamples.renderOnlyMentions("dashboard-dock-keys") {
            let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1155)
            let stops: [(String, DashboardPaneStop)] = [
                ("pull-request", .pullRequest("example.com/owner/repo#12321")), ("more", .moreArtifacts), ("artifact", .artifact("/tmp/Pane layout comparison.html")),
                ("field", .compose),
            ]
            for (name, stop) in stops {
                render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, paneCursor: stop, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-dock-keys-pane-\(name).png")
            }
            for width in [1962.0, 2560] {
                for open in [false, true] {
                    render(
                        dashboardPreviewView(pageWidth: CGFloat(width), pageHeight: 1075, cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, viewerOpen: open),
                        size: CGSize(width: CGFloat(width), height: 1075), to: "\(outputDir)/dashboard-dock-keys-page-\(Int(width))-\(open ? "artifact" : "pane").png"
                    )
                }
            }
            return true
        }
        // The two marks on the list: the pane's session (lit group panel, `item` fill) and the keyboard cursor (the `line` outline).
        if PreviewSamples.renderOnly?.contains(where: { $0.hasPrefix("dashboard-marks") }) == true {
            let size = CGSize(width: 1547, height: 1500)
            func marks(_ name: String, cursor: String, shown: String, keysAway: Bool = false) {
                render(dashboardPreviewView(cursorRowID: cursor, shownRowID: shown, keysInMessageField: keysAway, projectFilter: "/p/questmaster", designRows: true, v10: true, part: .rows), size: size, to: "\(outputDir)/dashboard-marks-\(name).png")
            }
            // The shown session on a master, the cursor on a worker of the next group; the shown session on a worker; both on one row (a worker, a master).
            marks("apart-master", cursor: "qm-22345678-w5", shown: "qm-32345678")
            marks("apart-worker", cursor: "qm-22345678-w5", shown: "qm-32345678-w3")
            marks("same-worker", cursor: "qm-32345678-w1", shown: "qm-32345678-w1")
            marks("same-master", cursor: "qm-32345678", shown: "qm-32345678")
            marks("keys-away", cursor: "qm-22345678-w5", shown: "qm-32345678", keysAway: true)
            return true
        }
        // The Project and Status filters together (the chips above the list), one of each, and neither (only the funnel).
        // RENDER_ONLY=dashboard-status-filters,dashboard-status-filter-done,dashboard-no-filters renders just these (each file stem), RENDER_SCALE=2.
        if PreviewSamples.renderOnlyLists("dashboard-status-filters") {
            let size = CGSize(width: 1962, height: 1075)
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678", projectFilters: ["/p/dotfiles", "/p/questmaster"], statusFilter: [.working, .idle, .blocked, .done]), size: size, to: "\(outputDir)/dashboard-status-filters.png")
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678", projectFilters: ["/p/questmaster"], statusFilter: [.done]), size: size, to: "\(outputDir)/dashboard-status-filter-done.png")
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678"), size: size, to: "\(outputDir)/dashboard-no-filters.png")
            return true
        }
        // The Log's chat bubbles: the pane mid-turn (a user and an agent bubble with code and a table, the live entry and Pondering), its receipt
        // outlines and its skeleton. RENDER_ONLY=dashboard-chat-bubbles-pane,dashboard-chat-bubbles-receipts,dashboard-chat-bubbles-skeleton (each file stem it renders), RENDER_SCALE=2.
        if PreviewSamples.renderOnlyMentions("dashboard-chat-bubbles") {
            let size = CGSize(width: DashboardLayout.paneWidth, height: 1900)
            render(dashboardPreviewView(cursorRowID: "qm-22345678", bubbleChat: true, designRows: true, v10: true, turn: .running, part: .pane), size: size, to: "\(outputDir)/dashboard-chat-bubbles-pane.png")
            render(dashboardPreviewView(cursorRowID: "qm-22345678", receipts: true, pendingSends: [.sending, .failed("not sent")], bubbleChat: true, designRows: true, v10: true, part: .pane), size: size, to: "\(outputDir)/dashboard-chat-bubbles-receipts.png")
            render(dashboardPreviewView(cursorRowID: "qm-22345678", bubbleChat: true, designRows: true, v10: true, paneLogPhase: .awaitingConversation, part: .pane), size: size, to: "\(outputDir)/dashboard-chat-bubbles-skeleton.png")
            return true
        }
        // The v10 design frames (scale 1): the whole page with a group selected at the design's 1962 and at 1920 and 1400, the rows alone with the cursor on a master with workers
        // and on another group, and the master pane with pull requests from the master and two workers.
        let v10Rows = CGSize(width: 1547, height: 1100)
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", designRows: true, v10: true), size: CGSize(width: 1962, height: 1075), to: "\(outputDir)/dashboard-v10-page.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", sidebarCursorSteps: 7, designRows: true, v10: true), size: CGSize(width: 1962, height: 1075), to: "\(outputDir)/dashboard-v10-page-quest-cursor.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", projectFilter: "/p/questmaster", designRows: true, v10: true), size: CGSize(width: 1962, height: 1075), to: "\(outputDir)/dashboard-v10-page-quest-filtered.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", unratedQuests: 14, designRows: true, v10: true), size: CGSize(width: 1962, height: 1075), to: "\(outputDir)/dashboard-v10-page-quests-14.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", unratedQuests: 0, designRows: true, v10: true), size: CGSize(width: 1962, height: 1075), to: "\(outputDir)/dashboard-v10-page-no-quests.png")
        let threshold = DashboardPageGeometry.minPageWidthWithSidebar
        for (name, width) in [("below", threshold - 1), ("at", threshold), ("1400", 1400), ("1500", 1500)] {
            render(dashboardPreviewView(pageWidth: CGFloat(width), cursorRowID: "qm-12345678", designRows: true, v10: true), size: CGSize(width: CGFloat(width), height: 1075), to: "\(outputDir)/dashboard-v10-threshold-\(name).png")
        }
        render(dashboardPreviewView(pageWidth: 1920, cursorRowID: "qm-22345678-w2", designRows: true, v10: true), size: CGSize(width: 1920, height: 1075), to: "\(outputDir)/dashboard-v10-page-1920.png")
        render(dashboardPreviewView(pageWidth: 1400, cursorRowID: "qm-22345678-w2", designRows: true, v10: true), size: CGSize(width: 1400, height: 1075), to: "\(outputDir)/dashboard-v10-page-1400.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", designRows: true, v10: true, part: .rows), size: v10Rows, to: "\(outputDir)/dashboard-v10-rows-master.png")
        render(dashboardPreviewView(cursorRowID: "qm-32345678", designRows: true, v10: true, part: .rows), size: v10Rows, to: "\(outputDir)/dashboard-v10-rows-other.png")
        // The Scry project alone: a master whose seven pull requests end in the `+n more` line, and folded workers with pull request marks.
        render(dashboardPreviewView(cursorRowID: "qm-62345678", projectFilter: "/p/scry", designRows: true, v10: true, part: .rows), size: CGSize(width: 1547, height: 560), to: "\(outputDir)/dashboard-v10-rows-more.png")
        render(dashboardPreviewView(designRows: true, v10: true, part: .plates), size: CGSize(width: DashboardLayout.paneWidth, height: 260), to: "\(outputDir)/dashboard-v10-plates.png")
        // The figure stands in the message field: the same field height for every class, and a worker's familiar.
        let slots = TrackerAvatarLibrary.sprites.keys.map { ($0, DashboardFigureLibrary.slot(for: $0, displayScale: 1)) }
        print("RenderPreview: message field height \(DashboardFigureLibrary.fieldHeight(displayScale: 1)); slots (width x height) "
            + slots.map { "\($0.0.kind):\($0.0) \(Int($0.1.width))x\(Int($0.1.height))" }.sorted().joined(separator: ", "))
        for (name, classID) in [("druid", "druid"), ("fighter", "fighter"), ("wizard", "wizard")] {
            dashboardClassOverrides = ["qm-22345678": classID]
            render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 1155), to: "\(outputDir)/dashboard-v10-pane-field-\(name).png")
        }
        dashboardClassOverrides = [:]
        render(dashboardPreviewView(cursorRowID: "qm-22345678-w1", designChat: true, designRows: true, v10: true, part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 1155), to: "\(outputDir)/dashboard-v10-pane-field-familiar.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 1155), to: "\(outputDir)/dashboard-v10-pane.png")
        // The pane with its Log ready, and a master's with its conversation still to come (the Log a skeleton).
        let settleSize = CGSize(width: DashboardLayout.paneWidth, height: 1155)
        render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, part: .pane), size: settleSize, to: "\(outputDir)/dashboard-pane-settle-master-settled.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678-w3", designChat: true, designRows: true, v10: true, part: .pane), size: settleSize, to: "\(outputDir)/dashboard-pane-settle-worker-settled.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, designRows: true, v10: true, paneLogPhase: .awaitingConversation, part: .pane), size: settleSize, to: "\(outputDir)/dashboard-pane-settle-master-awaiting.png")
        render(dashboardPreviewView(pageWidth: 1500), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678"), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-master.png")
        // The pane alone, 480 wide and as tall as the v8 design's master (1155) and worker (970) frames.
        let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1155)
        let workerPaneSize = CGSize(width: DashboardLayout.paneWidth, height: 970)
        // A master mid-turn (its latest message is the chat's italic, dimmer live entry; the list row's snippet is the same) and after the turn (the reply upright in both).
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .running), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-turn-running.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .ended), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-turn-ended.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .running, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-pane-turn-running.png")
        // The figure beside the message field: a master of classes of different widths and a worker's familiar, the foot of the pane.
        let figurePane = CGSize(width: DashboardLayout.paneWidth, height: 620)
        for (name, id, classID) in [
            ("cleric", "qm-12345678", "cleric"), ("druid", "qm-22345678", "druid"), ("barbarian", "qm-22345678", "barbarian"),
            ("paladin", "qm-32345678", "paladin"), ("rogue", "qm-42345678", "rogue"), ("worker-druid", "qm-22345678-w1", "druid"),
            ("worker-paladin", "qm-22345678-w1", "paladin"),
        ] {
            dashboardClassOverrides = [id: classID]
            render(dashboardPreviewView(cursorRowID: id, part: .pane), size: figurePane, to: "\(outputDir)/dashboard-figure-\(name).png")
        }
        dashboardClassOverrides = [:]
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .ended, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-pane-turn-ended.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .running, part: .rows), size: CGSize(width: 1547, height: 1300), to: "\(outputDir)/dashboard-rows-turn-running.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: .ended, part: .rows), size: CGSize(width: 1547, height: 1300), to: "\(outputDir)/dashboard-rows-turn-ended.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678"), size: CGSize(width: 1500, height: 800), to: "\(outputDir)/dashboard-master-short.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678", withConversation: false), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-master-latest-message.png")
        // The receipts: taken and queued entries, then sends the conversation does not hold yet (sending, sent, and a held one).
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678", receipts: true, pendingSends: [.sent, .sending]), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-receipts.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678", receipts: true, pendingSends: [.sent, .sending, .held("a dialog is open")]), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-receipt-held.png")
        render(dashboardPreviewView(pageWidth: 1500, hoveredRowID: "qm-22345678-w2"), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-hover.png")
        // The rows alone, a lit group (the Questmaster project): the pointer on a worker with the cursor on the master, and the cursor alone.
        let hoverRows = CGSize(width: 1547, height: 900)
        render(dashboardPreviewView(cursorRowID: "qm-32345678", hoveredRowID: "qm-32345678-w2", projectFilter: "/p/questmaster", designRows: true, v10: true, part: .rows), size: hoverRows, to: "\(outputDir)/dashboard-rows-hover-worker.png")
        render(dashboardPreviewView(cursorRowID: "qm-32345678", projectFilter: "/p/questmaster", designRows: true, v10: true, part: .rows), size: hoverRows, to: "\(outputDir)/dashboard-rows-cursor-master.png")
        // The project filter (Questmaster) with the keys in the list and in the sidebar; the pane's Workers and Pull Requests at its foot
        // with many, few and no workers or pull requests.
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678", projectFilter: "/p/questmaster"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-filter.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678", sidebarCursorSteps: 0, projectFilter: "/p/questmaster"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-filter-sidebar-keys.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678", sidebarCursorSteps: 1, projectFilter: "/p/questmaster"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-filter-sidebar-keys-on-active.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678", sidebarCursorSteps: 9, projectFilter: "/p/questmaster"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-filter-sidebar-keys-attention.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678", sidebarCursorSteps: 2, projectFilter: "/p/questmaster"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-filter-sidebar-keys-other.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-32345678"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-few.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-12345678"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-no-workers.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-42345678"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-none.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-42345678", withConversation: false), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-none-latest-message.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-many.png")
        // The worker rows at the v8 design's list width (1081 in a 1962 page), with the design's entries and two more.
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w2", designRows: true), size: CGSize(width: 1962, height: 1500), to: "\(outputDir)/dashboard-worker-rows.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678-w1"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-pane-worker.png")
        // The sidebar at the design's width (the page without the header), and with the keys on a project and on an Attention row.
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678"), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-sidebar.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678", sidebarCursorSteps: 1), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-sidebar-cursor-project.png")
        render(dashboardPreviewView(pageWidth: 1962, cursorRowID: "qm-22345678", sidebarCursorSteps: 5), size: CGSize(width: 1962, height: 1000), to: "\(outputDir)/dashboard-sidebar-cursor-attention.png")
        // The message field: a worker's pane and a master's, empty, with text, and showing why a send was held.
        let held = SessionSendPayload(sessionID: "qm-22345678", delivery: "", reason: "text is typed in the input line")
        render(dashboardPreviewView(pageWidth: 1500), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-send-worker-empty.png")
        render(dashboardPreviewView(pageWidth: 1500, draft: "Please rebase on main\nand run the tests again."), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-send-worker-text.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678"), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-send-master-empty.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678", draft: "Hold off on the symlink change.", sendReply: held), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-send-master-held.png")
        // A send in flight: the field takes no input, in the shared disabled look, with its text kept; the same draft at rest beside it.
        render(dashboardPreviewView(cursorRowID: "qm-22345678", draft: "Hold off on the symlink change.", keysInMessageField: true, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-send-master-rest-keys.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", draft: "Hold off on the symlink change.", sending: true, keysInMessageField: true, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-send-master-sending.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678-w3", draft: "Please rebase on main\nand run the tests again.", sending: true, part: .pane), size: workerPaneSize, to: "\(outputDir)/dashboard-send-worker-sending.png")
        // A draft longer than the field, scrolled to its end and to its start: the text stays above the quill's strip.
        let longDraft = (1...6).map { "Line \($0) of a long message to the worker." }.joined(separator: "\n")
        for (name, toEnd) in [("dashboard-send-long-end", true), ("dashboard-send-long-start", false)] {
            let page = NSHostingView(rootView: dashboardPreviewView(pageWidth: 1500, draft: longDraft).frame(width: 1500, height: 1100))
            renderView(page, size: CGSize(width: 1500, height: 1100), afterSettle: { root in
                for case let textView as NSTextView in allSubviews(of: root) {
                    if toEnd {
                        // As focusing the field puts the caret at the end of its text.
                        _ = textView.window?.makeFirstResponder(textView)
                        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
                        textView.scrollRangeToVisible(textView.selectedRange())
                    } else {
                        textView.scrollToBeginningOfDocument(nil)
                    }
                }
            }, to: "\(outputDir)/\(name).png")
        }
        // The keys in the message field: the list's cursor look is off, the cursor's group stays lit.
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678-w1", keysInMessageField: true), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-keys-in-field.png")
        render(newSessionView(.initial), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-init.png")
        render(newSessionView(.agentsLoading), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-agents-loading.png")
        render(newSessionView(.agentsDisabled), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-agents-disabled.png")
        render(newSessionView(.agentAvailabilityFailed), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-agents-failed.png")
        render(newSessionView(.filled), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session.png")
        render(newSessionView(.tabsFocused), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-tabs-focused.png")
        render(newSessionView(.modelSelect), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-model-select.png")
        render(newSessionView(.noEffort), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-no-effort.png")
        render(newQuestSheetView(), size: QuestFormMetrics.newSize, to: "\(outputDir)/new-quest-init.png")
        render(newQuestSheetView(attachments: true), size: QuestFormMetrics.newSize, to: "\(outputDir)/new-quest-attachments.png")
        let wrappingAttachments = ["first-design.png", "second-design.png", "notes.txt", "a-filename-that-is-far-too-long-to-fit-without-truncating-in-the-quest-modal.png", "reference.png"]
        render(newQuestSheetView(attachmentNames: wrappingAttachments), size: QuestFormMetrics.newSize, to: "\(outputDir)/new-quest-attachments-wrapped.png")
        render(newQuestSheetView(.editTagged, attachmentNames: wrappingAttachments), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-attachments-wrapped.png")
        let fullAttachments = (1...NewQuestFormModel.maxAttachments).map { "example-image-\($0).png" }
        render(newQuestSheetView(.editTagged, attachmentNames: fullAttachments), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-attachments-full.png")
        renderView(NSHostingView(rootView: newQuestSheetView(.editTagged, attachmentNames: fullAttachments)), size: QuestFormMetrics.editSize, afterSettle: { root in
            guard let scrollView = firstScrollView(in: root), let document = scrollView.documentView else { return }
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: max(0, document.bounds.height - scrollView.contentView.bounds.height)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }, to: "\(outputDir)/edit-quest-attachments-full-bottom.png")
        render(newQuestSheetView(.typingPath), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-quest.png")
        render(newQuestSheetView(.searchingProjects), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-quest-projects.png")
        render(newQuestSheetView(.editNoTags), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-no-tags.png")
        render(newQuestSheetView(.editTagged, attachments: true, focusAttachment: true), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-attachment-cursor.png")
        render(newQuestSheetView(.editTagged, attachments: true), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-attachments.png")
        render(newQuestSheetView(.editTagged), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-tags.png")
        render(newQuestSheetView(.editTagsOpen), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-tags-open.png")
        render(newQuestSheetView(.editTagsSearching), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-tags-search.png")
        render(newQuestSheetView(.editAllTypes), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-all-types.png")
        render(newQuestSheetView(.editSizeFocused), size: QuestFormMetrics.editSize, to: "\(outputDir)/edit-quest-size-focused.png")
        render(colorInputView(previewing: false), size: CGSize(width: 504, height: 151), to: "\(outputDir)/color-input.png")
        render(colorInputView(previewing: true), size: CGSize(width: 504, height: 151), to: "\(outputDir)/color-input-preview.png")
        let editSession = TrackerEditSession(sessionID: "qm-1", title: "Small Fixes", color: "orange", allowsColor: true)
        let editRepo = TrackerEditRepo(identity: PreviewSamples.codeFolder + "/questmaster/.git", name: "questmaster", color: "orange")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, initialFocus: .color, colorSearch: .editCurrent, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-open.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, initialFocus: .color, colorSearch: .seed("red"), dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-red.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: TrackerEditSession(sessionID: "qm-1", title: "", color: "", allowsColor: true), initialFocus: .color, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-none.png")
        let editMaster = TrackerEditSession(sessionID: "qm-1", title: "Title of the Session", color: "orange", allowsColor: true, portrait: .choosing(.cleric))
        let editWorker = TrackerEditSession(sessionID: "qm-1-w", title: "Review schema", color: "orange", allowsColor: false, portrait: .familiar(.cleric))
        render(editSheetCanvas(TrackerEditSessionSheet(session: editMaster, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-master.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editWorker, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-worker.png")
        // A master with no class: the Random silhouette; the first cycle picks paladin.
        let editUnassigned = TrackerEditSession(sessionID: "qm-3", title: "Title of the Session", color: "orange", allowsColor: true, portrait: .choosing(nil))
        var editUnassignedCycled = editUnassigned
        editUnassignedCycled.portrait.cycle()
        render(editSheetCanvas(TrackerEditSessionSheet(session: editUnassigned, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-master-unassigned.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editUnassignedCycled, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-master-unassigned-cycled.png")
        render(newSessionView(.classRandom), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-class-random.png")
        render(newSessionView(.classChosen), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-class-cleric.png")
        render(classPlatesView(), size: CGSize(width: 340, height: 360), to: "\(outputDir)/class-plates.png")
        render(trackerAllClassPlatesView(), size: CGSize(width: 580, height: 1240), to: "\(outputDir)/tracker-all-class-plates.png")
        render(classTrackerView(), size: CGSize(width: 340, height: 960), to: "\(outputDir)/class-tracker.png")
        renderTrackerBannerPreview(sessionClass: "wizard", to: "\(outputDir)/tracker-banner-wizard-shells.png")
        renderTrackerBannerPreview(sessionClass: "wizard", attachedID: "s1", to: "\(outputDir)/tracker-banner-shell-attached.png")
        renderTrackerBannerPreview(sessionClass: "wizard", showsShells: false, to: "\(outputDir)/tracker-banner-wizard-no-shells.png")
        renderTrackerBannerPreview(sessionClass: "paladin", to: "\(outputDir)/tracker-banner-paladin-shells.png")
        renderTrackerBannerPreview(sessionClass: "paladin", state: "working", tool: "Bash", to: "\(outputDir)/tracker-banner-paladin-circle.png")
        // Peak ground-effect extents from the bundled summoning loops; Barbarian's summon has no circle.
        for (sessionClass, frame) in [("barbarian", 1), ("bard", 4), ("cleric", 1), ("druid", 7), ("paladin", 8), ("rogue", 1), ("wizard", 1)] {
            renderTrackerBannerPreview(sessionClass: sessionClass, summonFrame: frame, to: "\(outputDir)/tracker-summoning-\(sessionClass).png")
        }
        render(trackerAvatarView(state: "working", tool: "Bash"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-avatar-channelling.png")
        render(trackerAvatarView(state: "blocked"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-avatar-calling-out.png")
        if let fixture = try? TrackerAvatarOverflowFixture.make() {
            render(trackerAvatarFrontView(sprites: fixture.sprites), size: TrackerAvatarFrontPreviewMetrics.canvas, to: "\(outputDir)/tracker-avatar-front.png")
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        render(trackerAvatarView(state: "idle", sessionClass: "bard"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-bard.png")
        render(trackerAvatarView(state: "idle", sessionClass: "wizard"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-wizard.png")
        render(trackerAvatarView(state: "idle", sessionClass: "paladin"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-paladin.png")
        render(trackerAvatarView(state: "idle", sessionClass: "cleric"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-cleric.png")
        render(trackerAvatarView(state: "idle", sessionClass: "rogue"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-rogue.png")
        for sessionClass in ["bard", "paladin", "wizard", "cleric", "rogue"] {
            render(trackerAvatarView(state: "blocked", sessionClass: sessionClass), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-avatar-calling-out-\(sessionClass).png")
        }
        render(trackerAvatarView(state: "idle", sessionClass: ""), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-tag-none.png")
        render(shellRowStatesView(), size: CGSize(width: 300, height: 500), to: "\(outputDir)/shell-rows.png")
        render(shellRowStatesView(gapless: true), size: CGSize(width: 300, height: 290), to: "\(outputDir)/shell-rows-stack.png")
        render(trackerWithShellsView(), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-shells.png")
        render(trackerWithShellsView(extraMasters: 9), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-shells-long.png")
        // The attached-session dot on a master, and on the master of an attached worker, each with the shell section.
        render(trackerWithShellsView(viewedShell: "m2"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-attached-dot.png")
        render(trackerWithShellsView(viewedShell: "m3-w1"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-attached-dot-worker.png")
        render(trackerCirclesView(attachedID: nil), size: CGSize(width: 340, height: 420), to: "\(outputDir)/tracker-circles.png")
        render(trackerCirclesView(attachedID: "b-w2"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-circles-worker-attached.png")
        // 14 shells at the 600pt minimum window, the last one attached: the section stops at 175 and scrolls to it.
        render(trackerWithShellsView(extraMasters: 9, extraShells: 11, viewedShell: "qm-shell-extra-10"), size: CGSize(width: 340, height: 600), to: "\(outputDir)/tracker-shells-crowded.png")
        render(editSheetCanvas(TrackerEditRepoSheet(repo: editRepo, dismiss: {}, save: { _ in true })), size: editCanvas, to: "\(outputDir)/edit-repo.png")
        render(editSheetCanvas(TrackerEditRepoSheet(repo: editRepo, colorSearch: .seed("o"), dismiss: {}, save: { _ in true })), size: editCanvas, to: "\(outputDir)/edit-repo-open.png")
        render(confirmationView(), size: CGSize(width: 420, height: 300), autoHeight: true, to: "\(outputDir)/confirmation.png")
        renderView(shellView(size: CGSize(width: 1100, height: 700)), size: CGSize(width: 1100, height: 700), to: "\(outputDir)/shell.png")
        masterScaleSheet(outputDir)
        render(breathingListView(), size: CGSize(width: 300, height: 720), to: "\(outputDir)/breathing-list.png")
        render(skeletonView(), size: CGSize(width: 340, height: 330), to: "\(outputDir)/tracker-skeleton.png")
        render(trackerEmptyView(), size: CGSize(width: 340, height: 330), to: "\(outputDir)/tracker-empty.png")
        render(TerminalAttachSkeleton(), size: CGSize(width: 520, height: 300), to: "\(outputDir)/terminal-skeleton.png")
        renderView(terminalEndedView(), size: CGSize(width: 520, height: 300), to: "\(outputDir)/terminal-ended.png")
        // The header alone, 20 in from the canvas's top left (the diff against the SVG's raster measures from there).
        render(trackerHeaderView(), size: CGSize(width: TrackerHeaderMetrics.size.width + Space.section, height: 90), to: "\(outputDir)/tracker-header.png")
        render(trackerView(), size: CGSize(width: 340, height: 700), to: "\(outputDir)/tracker.png")
        render(trackerView(connection: .reconnecting), size: CGSize(width: 340, height: 700), to: "\(outputDir)/tracker-reconnecting.png")
        render(trackerListDesignView(), size: CGSize(width: 340, height: 780), to: "\(outputDir)/tracker-list-design.png")
        render(TrackerPRBadgeFixture.view(), size: TrackerPRBadgeFixtureMetrics.canvasSize, to: "\(outputDir)/tracker-pr-badges.png")
        render(TrackerPRBadgeFixture.tallView(), size: TrackerPRBadgeFixtureMetrics.tallCanvasSize, to: "\(outputDir)/tracker-pr-badges-tall.png")
        render(TrackerPRBadgeFixture.view(unwatched: true), size: TrackerPRBadgeFixtureMetrics.canvasSize, to: "\(outputDir)/tracker-pr-badges-unwatched.png")
        render(trackerListStatusView(), size: CGSize(width: 340, height: 780), to: "\(outputDir)/tracker-list-status.png")
        render(trackerHealthPipsView(), size: CGSize(width: 340, height: 520), to: "\(outputDir)/tracker-health-pips.png")
        // The session banner's project bar as health pips, at the same scores as the plates, and with no score.
        render(
            VStack(spacing: Space.item) {
                ForEach([1.0, 0.55, 0], id: \.self) { selectedSessionTagView(healthScore: $0) }
                selectedSessionTagView()
            },
            size: CGSize(width: TrackerAvatarMetrics.slotWidth, height: 260), to: "\(outputDir)/selected-session-tag-health.png"
        )
        // The banner at its corner cases: a short title, one too long to fit, and the bar with no score and at 0, 5 and 10 pips.
        render(
            VStack(spacing: Space.item) {
                selectedSessionTagView(title: "Hi", healthScore: 0.5)
                selectedSessionTagView(title: "A session title far too long for the banner to hold on one line", healthScore: 1)
                selectedSessionTagView(healthScore: 0)
                selectedSessionTagView(healthScore: 0.5)
                selectedSessionTagView(healthScore: 1)
                selectedSessionTagView()
            },
            size: CGSize(width: TrackerAvatarMetrics.slotWidth, height: 390), to: "\(outputDir)/selected-session-tag-corners.png"
        )
        render(trackerListGapsView(), size: CGSize(width: 340, height: 820), to: "\(outputDir)/tracker-list-gaps.png")
        // The status list at the shell's real tracker column width, on a wider canvas: past the column's edge shows
        // whether the plates' bands and shadows survive the list's clip.
        render(
            trackerListStatusView().frame(width: ShellMetrics.splitLayoutMetrics.trackerMaxWidth).frame(maxWidth: .infinity, alignment: .leading),
            size: CGSize(width: 340, height: 780),
            to: "\(outputDir)/tracker-list-column.png"
        )
        // The header at the design's own 631 wide: the mock's state (tracker shown, Worker Log and Watcher open,
        // caffeinate on), and everything at rest.
        render(appIconSheetView(), size: CGSize(width: 620, height: 1680), to: "\(outputDir)/app-icon-sheet.png")
        renderView(actionBarHeaderView(), size: CGSize(width: 631, height: ActionBarMetrics.height), to: "\(outputDir)/action-bar.png")
        renderView(workerReturnHeaderView(), size: CGSize(width: 631, height: 110), to: "\(outputDir)/worker-return-header.png")
        recordWorkerReturnMotion(to: outputDir)
        renderView(
            actionBarHeaderView(trackerVisible: false, caffeineActive: false, dockPanels: DockPanels()),
            size: CGSize(width: 631, height: ActionBarMetrics.height),
            to: "\(outputDir)/action-bar-rest.png"
        )
        // The page switch: the terminal selected and the Battle Report with its tally, at widths that take the labelled form, the tally's dots and the icon form.
        let tallyStore = actionBarTallyStore()
        for (name, width, open) in [("terminal", 1000.0, false), ("battle-report", 1000, true), ("battle-report-narrow", 780, true), ("battle-report-tight", 700, true), ("icons-terminal", 470, false), ("icons-battle-report", 470, true)] {
            renderView(
                actionBarHeaderView(dashboardOpen: open, dashboard: tallyStore),
                size: CGSize(width: width, height: ActionBarMetrics.height),
                to: "\(outputDir)/action-bar-switch-\(name).png"
            )
        }
        // The page's right column closed, and showing Artifacts: the toggle and the Artifacts button raised in turn.
        tallyStore.navigator.toggleColumn()
        renderView(
            actionBarHeaderView(dashboardOpen: true, dashboard: tallyStore),
            size: CGSize(width: 1000, height: ActionBarMetrics.height),
            to: "\(outputDir)/action-bar-switch-battle-report-column-closed.png"
        )
        tallyStore.navigator.toggleArtifacts()
        renderView(
            actionBarHeaderView(dashboardOpen: true, dashboard: tallyStore),
            size: CGSize(width: 1000, height: ActionBarMetrics.height),
            to: "\(outputDir)/action-bar-switch-battle-report-artifacts.png"
        )
        render(actionBarButtonStatesView(), size: CGSize(width: actionBarButtonStatesWidth, height: ActionBarMetrics.height), to: "\(outputDir)/action-bar-states.png")
        // The Watcher panel as the Session Detail Dock draws it, and a row of it as the Pull Request Item draws it.
        renderView(watcherPanelView(), size: CGSize(width: 482, height: 305), to: "\(outputDir)/watcher-panel.png")
        renderView(watcherPanelView(state: .empty), size: CGSize(width: 482, height: 305), to: "\(outputDir)/watcher-panel-empty.png")
        renderView(watcherPanelView(state: .notice), size: CGSize(width: 482, height: 305), to: "\(outputDir)/watcher-panel-notice.png")
        render(watcherRowsView(highlight: 1, rows: watcherDesignRows()), size: CGSize(width: 480, height: 270), to: "\(outputDir)/watcher-rows-design.png")
        render(watcherRowsView(highlight: nil, rows: watcherDesignRows()), size: CGSize(width: 480, height: 270), to: "\(outputDir)/watcher-rows-design-rest.png")
        render(watcherRowsView(highlight: nil, rows: watcherCountRows()), size: CGSize(width: 480, height: 270), to: "\(outputDir)/watcher-rows-counts.png")
        render(watcherRowsView(highlight: nil, rows: watcherReviewRows()), size: CGSize(width: 480, height: 270), to: "\(outputDir)/watcher-rows-reviews.png")
        render(watcherRowsView(highlight: nil, rows: watcherConflictRows()), size: CGSize(width: 480, height: 270), to: "\(outputDir)/watcher-rows-conflicts.png")
        render(watcherRowsView(highlight: nil, rows: watcherLoadingRows()), size: CGSize(width: 480, height: 170), to: "\(outputDir)/watcher-rows-loading.png")
        render(watcherRowsView(highlight: nil, rows: watcherSqueezeRows()), size: CGSize(width: 300, height: 90), to: "\(outputDir)/watcher-rows-squeezed.png")
        render(pullRequestItemView(), size: CGSize(width: 686, height: 156), to: "\(outputDir)/pull-request-item.png")
        // The dock split: Watcher over the artifacts or the worker chat, each alone, and either panel with the keys.
        let splitCanvas = CGSize(width: DockWidthPreference.panelWidth + 2 * Space.section, height: 900)
        renderView(dockSplitView(bottom: .artifacts, focus: nil), size: splitCanvas, to: "\(outputDir)/dock-split-artifacts.png")
        renderView(dockSplitView(bottom: .workerChat, focus: nil), size: splitCanvas, to: "\(outputDir)/dock-split-worker-chat.png")
        renderView(dockSplitView(bottom: nil, focus: .top), size: splitCanvas, to: "\(outputDir)/dock-split-only-watcher.png")
        renderView(dockSplitView(bottom: .artifacts, top: false, focus: .bottom), size: splitCanvas, to: "\(outputDir)/dock-split-only-bottom.png")
        renderView(dockSplitView(bottom: .workerLog(), top: false, focus: .bottom), size: splitCanvas, to: "\(outputDir)/dock-split-only-worker-log.png")
        renderView(dockSplitView(bottom: .artifacts, focus: .top), size: splitCanvas, to: "\(outputDir)/dock-split-focused-top.png")
        renderView(dockSplitView(bottom: .artifacts, focus: .bottom), size: splitCanvas, to: "\(outputDir)/dock-split-focused-bottom.png")
        // The Worker Log filter in the split: its chip, open dropdown and worker tabs in the bottom panel under Watcher.
        renderView(dockSplitView(bottom: .workerLog(), focus: .bottom), size: splitCanvas, to: "\(outputDir)/dock-split-worker-log-filter-open.png")
        renderView(dockSplitView(bottom: .workerLog(menuOpen: false), focus: .bottom), size: splitCanvas, to: "\(outputDir)/dock-split-worker-log-filter-closed.png")
        render(workerChatView(), size: CGSize(width: DockWidthPreference.panelWidth, height: 640), to: "\(outputDir)/worker-chat.png")
        let logDock = CGSize(width: DockWidthPreference.panelWidth + 2, height: 1020)
        renderView(workerLogDockView(menuOpen: true), size: logDock, to: "\(outputDir)/worker-log-filter-open.png")
        renderView(workerLogDockView(menuOpen: false), size: logDock, to: "\(outputDir)/worker-log-filter-closed.png")
        renderView(workerLogDockView(menuOpen: false, filtered: false), size: logDock, to: "\(outputDir)/worker-log-unfiltered.png")
        // Compact lines by default; the Full transcript draws each one in full, with its top bar button filled.
        renderView(workerLogDockView(menuOpen: false, filtered: false, fullTranscript: true), size: logDock, to: "\(outputDir)/worker-log-full-transcript.png")
        renderView(workerLogNothingMatchesView(), size: CGSize(width: logDock.width, height: 480), to: "\(outputDir)/worker-log-filter-nothing-matches.png")
        // The feed's top edge under the header: with the chip and with none; the lines scrolled up under the fade (the
        // follower's usual place) and the feed scrolled to its top.
        let headerFade = CGSize(width: logDock.width, height: 400)
        renderView(workerLogDockView(menuOpen: false), size: headerFade, to: "\(outputDir)/header-fade-chips.png")
        renderView(workerLogDockView(menuOpen: false), size: headerFade, afterSettle: scrollFeedToTop, to: "\(outputDir)/header-fade-chips-top.png")
        renderView(workerLogDockView(menuOpen: false, filtered: false), size: headerFade, to: "\(outputDir)/header-fade-no-chips.png")
        renderView(workerLogDockView(menuOpen: false, filtered: false), size: headerFade, afterSettle: scrollFeedToTop, to: "\(outputDir)/header-fade-no-chips-top.png")
        renderView(workerLogPendingView(), size: headerFade, to: "\(outputDir)/header-fade-pending.png")
        // A dock too short for the dropdown's rows: it stops 20 above the bottom and scrolls, the cursor on the last row.
        let shortDock = CGSize(width: logDock.width, height: 260)
        renderView(workerLogDockView(menuOpen: true, cursor: WorkerLogAction.allCases.count - 1), size: shortDock, to: "\(outputDir)/worker-log-filter-scroll.png")
        renderView(workerLogDockView(menuOpen: true, cursor: 0), size: shortDock, to: "\(outputDir)/worker-log-filter-scroll-top.png")
        render(workerLogPanelDesignView(), size: CGSize(width: 172, height: 250), to: "\(outputDir)/worker-log-filter-panel.png")
        // The pointer over "Status" (row 2) while the cursor is on the first row, on the dock's own fill.
        render(workerLogPanelDesignView(hovering: 2).background(AppPalette.panel.swiftUI), size: CGSize(width: 172, height: 250), to: "\(outputDir)/worker-log-filter-hover.png")
        render(workerLogChipsDesignView(), size: CGSize(width: 420, height: 72), to: "\(outputDir)/worker-log-filter-chips.png")
        // The Worker Log's bottom block with familiars (wizards in different states): All with four workers, with
        // nine (some scrolled off, with the side fades), with two, a worker's tab with and without a health score, and with no familiars.
        renderView(workerLogDockView(menuOpen: false, workers: 4, familiars: true), size: logDock, to: "\(outputDir)/worker-log-sprites-all-4.png")
        renderView(workerLogDockView(menuOpen: false, workers: 9, familiars: true), size: logDock, to: "\(outputDir)/worker-log-sprites-all-9.png")
        renderView(workerLogDockView(menuOpen: false, workers: 2, familiars: true), size: logDock, to: "\(outputDir)/worker-log-sprites-all-2.png")
        renderView(workerLogDockView(menuOpen: false, workers: 1, familiars: true, health: 0.55), size: logDock, to: "\(outputDir)/worker-log-sprites-lone.png")
        renderView(workerLogDockView(menuOpen: false, workers: 4, selected: "w1", familiars: true, health: 0.55), size: logDock, to: "\(outputDir)/worker-log-sprites-worker-health.png")
        renderView(workerLogDockView(menuOpen: false, workers: 4, selected: "w1", familiars: true, health: 0.55, tui: true), size: logDock, to: "\(outputDir)/worker-log-sprites-worker-health-tui.png")
        renderView(workerLogDockView(menuOpen: false, workers: 4, selected: "w1", familiars: true), size: logDock, to: "\(outputDir)/worker-log-sprites-worker-no-health.png")
        renderView(workerLogDockView(menuOpen: false, workers: 9, selected: "w5", familiars: true), size: logDock, to: "\(outputDir)/worker-log-sprites-worker-9.png")
        // Familiars draw past the band's top, over the feed's last lines: the wizards calling out (a bubble) and idling (sparks), the bards' effects, a
        // sorcerer's entrance (the tallest frames) at ticks from the landing, and the familiar beside the plate with its effects and its bubble.
        let overflowDock = CGSize(width: logDock.width, height: 560)
        renderView(workerLogDockView(menuOpen: false, workers: 4, familiars: true), size: overflowDock, to: "\(outputDir)/worker-log-overflow-all-wizard.png")
        renderView(workerLogDockView(menuOpen: false, workers: 4, familiars: true, classID: "bard"), size: overflowDock, to: "\(outputDir)/worker-log-overflow-all-bard.png")
        for ticks in [0, 3, 6] {
            renderView(workerLogEntranceDockView(classID: "cleric", ticks: ticks), size: overflowDock, to: "\(outputDir)/worker-log-overflow-entrance-cleric-\(ticks).png")
        }
        // A master's first worker: its familiar plays its entrance beside the plate from the join, at the start, the tallest frame and the end,
        // and then rests. Clerics and sorcerers have the tallest entrances.
        for classID in ["cleric", "sorcerer"] {
            for (label, ticks) in loneEntranceTicks(classID: classID) {
                renderView(workerLogLoneEntranceDockView(classID: classID, ticks: ticks), size: overflowDock, to: "\(outputDir)/worker-log-lone-entrance-\(classID)-\(label).png")
            }
        }
        renderView(workerLogDockView(menuOpen: false, workers: 4, selected: "w4", familiars: true, health: 0.55), size: overflowDock, to: "\(outputDir)/worker-log-overflow-worker-calling-out.png")
        renderView(workerLogDockView(menuOpen: false, workers: 4, selected: "w1", familiars: true, health: 0.55, classID: "bard"), size: overflowDock, to: "\(outputDir)/worker-log-overflow-worker-bard.png")
        // A joined familiar's entrance on its landed pill, at ticks from the landing: the pedestal first, then the entrance plays.
        render(workerLogEntranceView(), size: CGSize(width: 780, height: 180), to: "\(outputDir)/worker-log-sprites-entrance.png")
        renderView(workerLogDockView(menuOpen: false, selected: "w2"), size: logDock, to: "\(outputDir)/worker-log-tabs-dock.png")
        renderView(workerLogDockView(menuOpen: false, workers: 9, selected: "w5"), size: logDock, to: "\(outputDir)/worker-log-tabs-dock-overflow.png")
        // The worker tag: alone at the size of `Chat Worker Tag.png`, in the Worker Log as `Worker Chat (Worker Focus).png` draws
        // it, and in the states the log can hold it in.
        render(workerTagDesignView(), size: CGSize(width: 283, height: 58), to: "\(outputDir)/worker-tag.png")
        render(workerTagDesignView(mode: "headless"), size: CGSize(width: 283, height: 58), to: "\(outputDir)/worker-tag-headless.png")
        renderView(workerLogFocusView(), size: CGSize(width: 480, height: 1015), to: "\(outputDir)/worker-log-worker-focus.png")
        // The v3 design's two frames: `Worker Chat (All).png` (three agents, 2 2 1) and `Worker Chat (Worker Focus).png`, over the same five workers.
        renderView(workerLogV3View(selectsWorker: false), size: CGSize(width: 482, height: 1020), to: "\(outputDir)/worker-log-v3-all.png")
        renderView(workerLogV3View(selectsWorker: true), size: CGSize(width: 480, height: 1015), to: "\(outputDir)/worker-log-v3-focus.png")
        // The worker item's health pips at 10, 5 and 1 filled, on the Worker Log's panel.
        render(
            VStack(spacing: Space.item) {
                ForEach([1.0, 0.5, 0.1], id: \.self) { score in
                    let row = workerTagRow(healthScore: score)
                    workerItem(row, title: row.title)
                }
            }
            .padding(Space.item).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(AppPalette.panel.swiftUI),
            size: CGSize(width: 283, height: 200), to: "\(outputDir)/worker-tag-health.png"
        )
        render(workerTagStatesView(), size: CGSize(width: 440, height: 8 * 60 + 40), to: "\(outputDir)/worker-tag-states.png")
        render(workerTagCompactingView(), size: CGSize(width: 440, height: 6 * 50 + 50), to: "\(outputDir)/worker-tag-compacting.png")
        renderView(workerLogFocusView(compacting: true), size: CGSize(width: 480, height: 1015), to: "\(outputDir)/worker-log-compacting.png")
        render(workerChatFeedView(rounds: 1), size: CGSize(width: DockWidthPreference.panelWidth, height: 400), to: "\(outputDir)/worker-chat-feed-overflow.png")
        render(workerChatFeedView(rounds: 0, entryLimit: 3), size: CGSize(width: DockWidthPreference.panelWidth, height: 400), to: "\(outputDir)/worker-chat-feed-few.png")
        render(chatItemDesignView(), size: CGSize(width: 480, height: 32), to: "\(outputDir)/chat-item-design.png")
        render(chatItemTextDesignView(), size: CGSize(width: 441, height: 174), to: "\(outputDir)/chat-item-text-design.png")
        render(chatItemWrappedView(), size: CGSize(width: DockWidthPreference.panelWidth, height: 120), autoHeight: true, to: "\(outputDir)/chat-item-wrapped.png")
        renderView(shellWithHeaderView(size: CGSize(width: 1400, height: 900), trackerVisible: true, dockVisible: true), size: CGSize(width: 1400, height: 900), to: "\(outputDir)/shell-with-header.png")
        renderView(shellWithHeaderView(size: CGSize(width: 1400, height: 900), trackerVisible: false, dockVisible: true), size: CGSize(width: 1400, height: 900), to: "\(outputDir)/shell-with-header-tracker-hidden.png")
        renderView(shellWithHeaderView(size: CGSize(width: 1400, height: 900), trackerVisible: true, dockVisible: false), size: CGSize(width: 1400, height: 900), to: "\(outputDir)/shell-with-header-dock-hidden.png")
        for role in ["shell", "master", "circles", "overflow", "master-yellow", "master-magenta", "stopped", "shell-selected", "shell-selected-unfocused", "master-attached", "circles-attached", "master-selected", "circles-selected", "overflow-selected", "shell-selected-error", "master-selected-error", "master-selected-attached", "master-selected-attached-unfocused", "master-idle", "master-idle-selected", "master-blocked", "master-done", "master-needs-input", "master-error", "master-blocked-selected", "master-done-selected", "master-needs-input-selected", "master-error-selected", "master-design", "circles-design", "master-design-idle", "overflow-design-idle", "master-compacting", "master-idle-compacting", "circles-compacting"] {
            render(nameplateFixtureView(role: role), size: CGSize(width: 340, height: 380), to: "\(outputDir)/nameplate-\(role).png")
        }
        for fixture in ["master", "list", "shimmer"] {
            render(castFixtureView(fixture), size: CGSize(width: 340, height: 420), to: "\(outputDir)/cast-\(fixture).png")
        }
        render(familiarSlotsView(), size: CGSize(width: 1290, height: 1925), to: "\(outputDir)/familiar-slots.png")
        render(elementalEffectsView(), size: CGSize(width: 1300, height: 1), autoHeight: true, to: "\(outputDir)/elemental-effects.png")
        render(portraitNumbersView(), size: CGSize(width: 140, height: 60), to: "\(outputDir)/portrait-numbers.png")
        render(dockTopBarView(route: .list), size: CGSize(width: 344, height: 40), to: "\(outputDir)/dock-top-bar-list.png")
        render(dockTopBarView(route: .viewer), size: CGSize(width: 344, height: 40), to: "\(outputDir)/dock-top-bar-viewer.png")
        render(artifactViewerView(lightDocument: false), size: CGSize(width: 344, height: 470), to: "\(outputDir)/artifact-viewer-dark.png")
        render(artifactViewerView(lightDocument: true), size: CGSize(width: 344, height: 470), to: "\(outputDir)/artifact-viewer-light.png")
        render(ArtifactViewerPane(displayState: .viewing(previewHTMLArtifact(lightDocument: false)), reloadNonce: 0, onOpenExternal: { _ in }, ruleListCompiler: FailingRuleListCompiler()), size: CGSize(width: 344, height: 470), to: "\(outputDir)/artifact-viewer-blocked.png")
        render(artifactListView(showFilter: true), size: CGSize(width: 300, height: 180), to: "\(outputDir)/artifact-filter.png")
        render(artifactListView(showFilter: true, suggesting: true), size: CGSize(width: 300, height: 180), to: "\(outputDir)/artifact-filter-suggestions.png")
        render(artifactListView(selectMode: true), size: CGSize(width: 300, height: 260), to: "\(outputDir)/artifact-select-list.png")
        render(artifactListView(focused: false), size: CGSize(width: 300, height: 260), to: "\(outputDir)/artifact-list-unfocused.png")
        // The Quest Log at its fixed size, over the same quests.
        let layout = QuestLogLayout(sheetSize: QuestLogMetrics.sheetSize)
        render(QuestLogView(store: questLogStore(attachments: true, focusAttachment: true), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-attachment-cursor.png")
        render(QuestLogView(store: questLogStore(attachments: true), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-attachments.png")
        render(QuestLogView(store: questLogStore(), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log.png")
        render(QuestLogView(store: questLogStore(selecting: "dotfiles-1"), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-nobody.png")
        render(QuestLogView(store: questLogStore(tab: "questmaster"), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-tab.png")
        render(QuestLogView(store: questLogStore(), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-tabs-centred.png")
        render(QuestLogView(store: questLogOverflowStore(), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-tabs-overflow.png")
        render(QuestLogView(store: questLogStore(), filter: questLogFilter(tokens: ["@type:bug", "@size:S"]), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-filtered.png")
        render(
            QuestLogView(store: questLogStore(), filter: questLogFilter(typing: "@type:"), layout: layout, previewFocused: true, onCommand: { _ in }),
            size: layout.sheetSize,
            to: "\(outputDir)/quest-log-suggestions.png"
        )
        render(QuestLogView(store: questLogStore(), filter: questLogFilter(typing: "gjpqy"), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-filter-typed.png")
        render(QuestLogView(store: questLogStore(longBody: true), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-long.png")
        render(QuestLogView(store: questLogStore(empty: true), filter: questLogFilter(), layout: layout, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-empty.png")
        renderView(questLogWindowView(), size: questLogWindow, to: "\(outputDir)/quest-log-window.png")
        recordQuestLogAnimations(to: outputDir)
        recordCompactingPulse(to: outputDir)
        recordRefreshSpinner(to: outputDir)
        recordTrackerAvatarMotion(to: outputDir)
        recordTrackerAvatarRound2(to: outputDir)
        recordTrackerAvatarAllPoses(to: outputDir)
        renderTrackerAvatarStills(to: outputDir)
        // A long quest scrolled partway down, with the overflow cue at the page's bottom edge.
        let scrolledPage = QuestLogPageScroll()
        scrolledPage.previewOffset = 160
        render(QuestLogView(store: questLogStore(longBody: true), filter: questLogFilter(), layout: layout, pageScroll: scrolledPage, onCommand: { _ in }), size: layout.sheetSize, to: "\(outputDir)/quest-log-long-scrolled.png")
        render(newSessionSheetView(title: "gjpqy quest", path: "/tmp/gjpqy/project"), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-descenders.png")
        render(newSessionSheetView(), size: NewSessionSheetModel.sheetSize, to: "\(outputDir)/new-session-sheet.png")
        let window = CGSize(width: 1400, height: 900)
        renderView(modalWindowView(newQuestSheetView()), size: window, to: "\(outputDir)/modal-new-quest-window.png")
        renderView(modalWindowView(newSessionSheetView()), size: window, to: "\(outputDir)/modal-new-session-window.png")
        renderView(modalWindowView(settingsView()), size: window, to: "\(outputDir)/modal-settings-window.png")
        renderView(modalWindowView(overQuestLog: true, DestructiveConfirmationSheetView(spec: .deleteQuests(count: 1), onDecision: { _ in })), size: window, to: "\(outputDir)/modal-confirm-over-quest-log.png")
        renderView(modalWindowView(overQuestLog: true, newQuestSheetView()), size: window, to: "\(outputDir)/modal-new-quest-over-quest-log.png")
        // The shared background alone, at the Quest Log design's size, for diffing against its outer path.
        render(Color.clear.scoopedPanel(), size: QuestLogMetrics.sheetSize, to: "\(outputDir)/scooped-panel.png")
        let pane = CGSize(width: 480, height: 1015)
        renderView(artifactPaneView(highlight: 2, suggesting: true), size: pane, to: "\(outputDir)/artifact-pane.png")
        renderView(artifactPaneView(highlight: 4, focused: false), size: pane, to: "\(outputDir)/artifact-pane-unfocused.png")
        renderView(artifactPaneView(highlight: nil), size: pane, to: "\(outputDir)/artifact-pane-rest.png")
        renderView(artifactPaneView(highlight: nil, session: true), size: pane, to: "\(outputDir)/artifact-pane-session.png")
        // The narrowest dock (`DockWidthPreference.minWidth`), where the tabs have the least room either side.
        let narrow = CGSize(width: DockWidthPreference.minWidth, height: pane.height)
        renderView(artifactPaneView(highlight: nil, session: true), size: narrow, to: "\(outputDir)/artifact-pane-session-narrow.png")
        render(artifactHoverView(), size: CGSize(width: 400, height: 260), to: "\(outputDir)/artifact-hover.png")
        renderView(artifactPaneView(highlight: 1, marked: [0, 2], missing: [1, 3]), size: pane, to: "\(outputDir)/artifact-pane-marked.png")
        renderView(artifactPaneView(highlight: nil, empty: true), size: pane, to: "\(outputDir)/artifact-pane-empty.png")
        renderView(artifactPaneView(highlight: nil, empty: true, allTab: true), size: pane, to: "\(outputDir)/artifact-pane-empty-all.png")
        renderView(artifactPaneView(highlight: nil, empty: true, viewer: true), size: pane, to: "\(outputDir)/artifact-viewer-empty.png")
        renderView(dockBarView(.viewer), size: CGSize(width: 480, height: 200), to: "\(outputDir)/dock-viewer.png")
        renderView(dockBarView(.workerChat), size: CGSize(width: DockWidthPreference.panelWidth, height: 200), to: "\(outputDir)/dock-worker-chat.png")
        renderView(dockBarView(.workerChatEmpty), size: CGSize(width: DockWidthPreference.panelWidth, height: 640), to: "\(outputDir)/worker-chat-empty.png")
        renderView(dockFrameView(focused: true), size: CGSize(width: 384, height: 440), to: "\(outputDir)/dock-frame-focused.png")
        renderView(dockFrameView(focused: false), size: CGSize(width: 384, height: 440), to: "\(outputDir)/dock-frame-unfocused.png")
        render(ToastBanner(message: "Copied qm-1783901769").background(AppPalette.window.swiftUI), size: CGSize(width: 400, height: 100), to: "\(outputDir)/toast.png")
        render(settingsView(), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings.png")
        render(settingsView(disabledAgent: "claude"), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-agent-disabled.png")
        render(settingsView(searchField: .model), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-model-search.png")
        render(settingsView(searchField: .effort), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-reasoning-search.png")
        render(settingsView(loading: true), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-skeleton.png")
        render(tmuxSettingsView(), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-tmux.png")
        render(projectsSettingsView(), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-projects.png")
        render(projectsSettingsView(arranging: true), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-projects-arrange.png")
        render(projectsSettingsView(folders: settingsUnlistedFolders), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-projects-folders.png")
        let projectsDirty = projectsDirtyView()
        renderView(NSHostingView(rootView: projectsDirty.view), size: SettingsSheetLayout.minimumSize, afterSettle: projectsDirty.settle, to: "\(outputDir)/settings-projects-dirty.png")
        for (state, name) in [(InstructionsPreviewState.clean, ""), (.dirty, "-dirty"), (.conflict, "-conflict")] {
            let project = projectSettingsView(state)
            renderView(NSHostingView(rootView: project.view), size: SettingsSheetLayout.minimumSize, afterSettle: project.settle, to: "\(outputDir)/settings-project\(name).png")
            let instructions = instructionsSettingsView(state)
            renderView(NSHostingView(rootView: instructions.view), size: SettingsSheetLayout.minimumSize, afterSettle: instructions.settle, to: "\(outputDir)/settings-instructions\(name).png")
        }
        render(settingsSectionView(.display), size: SettingsSheetLayout.minimumSize, to: "\(outputDir)/settings-display.png")
        let quitSlots = [
            DirtyInstructionsSlot(slot: InstructionsSlot(scope: .general, audience: .master), label: "General \u{00B7} Master"),
            DirtyInstructionsSlot(slot: InstructionsSlot(scope: .project(settingsProjects[2].id), audience: .shared), label: "\(settingsProjects[2].name) \u{00B7} Shared instructions"),
        ]
        render(QuitPromptSheetView(model: QuitPromptModel(slots: quitSlots)), size: CGSize(width: QuitPromptMetrics.width, height: 270), to: "\(outputDir)/settings-quit.png")
        renderView(modalWindowView(QuitPromptSheetView(model: QuitPromptModel(slots: quitSlots))), size: CGSize(width: 1400, height: 900), to: "\(outputDir)/modal-quit-window.png")
        render(projectEditView(), size: projectEditSize(fields: 3), to: "\(outputDir)/settings-project-add.png")
        // Settings in the main window, through the modal host, at the window sizes that matter: one that forces the fit (1000 x 700), one just
        // above the minimum sheet, a laptop and
        // a full 2560 x 1440 screen less its menu bar.
        for window in [CGSize(width: 1000, height: 700), CGSize(width: 1100, height: 800), CGSize(width: 1440, height: 900), CGSize(width: 2560, height: 1415)] {
            let name = "\(Int(window.width))x\(Int(window.height))"
            renderView(modalWindowView(size: window, settingsView()), size: window, to: "\(outputDir)/settings-window-\(name).png")
            renderView(modalWindowView(size: window, instructionsSettingsView().view), size: window, to: "\(outputDir)/settings-window-instructions-\(name).png")
            renderView(modalWindowView(size: window, tmuxSettingsView()), size: window, to: "\(outputDir)/settings-window-tmux-\(name).png")
        }
        print("RenderPreview: done")
        exit(0)
    }

    /// A (non-flipped) view as Core Animation is showing it right now: its presentation layers rendered into a bitmap,
    /// cropped to `rect` in points from the top left.
    @MainActor
    static func captureLayers(of root: NSView, scale: CGFloat, rect: CGRect? = nil) -> CGImage? {
        let rect = rect ?? root.bounds
        guard let layer = root.layer else {
            return nil
        }
        // The layer and the bitmap both run y up, so only the crop's origin flips.
        return PreviewCapture.image(of: layer, size: rect.size, scale: scale) {
            $0.translateBy(x: -rect.minX, y: -(root.bounds.height - rect.maxY))
        }
    }

    /// Records a real animation: lays `root` out in an off-screen window, runs `start`, then snapshots the window
    /// every 1/`fps` s for `duration` s into `<dir>/<name>-frames/NNN.png`. Only runs when RENDER_ONLY names it.
    /// `capturesLayers` snapshots Core Animation's presentation layers (`captureLayers`, so `root` must be a plain view),
    /// which is the only place an animation it runs itself shows its in-between values; `cacheDisplay` draws the model values.
    @MainActor
    static func recordAnimation(_ name: String, root: NSView, size: CGSize, crop: CGRect, duration: Double, fps: Double = 30, capturesLayers: Bool = false, to dir: String, start: () -> Void) {
        let environment = ProcessInfo.processInfo.environment
        guard PreviewSamples.renderOnlyLists(name) else {
            return
        }
        let scale = CGFloat(Int(environment["RENDER_SCALE"] ?? "") ?? 1)
        warmUpFirstWindow()
        root.frame = NSRect(origin: .zero, size: size)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = root
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let frames = "\(dir)/\(name)-frames"
        try? FileManager.default.createDirectory(atPath: frames, withIntermediateDirectories: true)
        start()
        let began = Date()
        var index = 0
        // Whole-view snapshots (a sub-rect snapshot draws the in-window modal host out of place), cropped to `crop`
        // (points from the top left) as they're saved.
        var captured: [CGImage] = []
        while Date().timeIntervalSince(began) < duration {
            RunLoop.current.run(until: began.addingTimeInterval(Double(index) / fps))
            if capturesLayers {
                if let image = captureLayers(of: root, scale: scale) {
                    captured.append(image)
                }
            } else {
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    break
                }
                bitmap.size = size
                root.cacheDisplay(in: root.bounds, to: bitmap)
                if let image = bitmap.cgImage {
                    captured.append(image)
                }
            }
            index += 1
        }
        let pixelCrop = CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale)
        for (frame, image) in captured.enumerated() {
            guard let cropped = image.cropping(to: pixelCrop) else {
                continue
            }
            try? NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/%03d.png", frames, frame)))
        }
        window.orderOut(nil)
        print("RenderPreview: recorded \(index) frames to \(frames)")
    }

    /// Every decided icon, one row each: the line drawing at 12, 14, 15, 20 and 40pt, then the filled drawing at 20pt. It is the
    /// review sheet for the glyph set, on the panel fill so the knock-outs show what they cut.
    private static func appIconSheetView() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(AppIcon.allCases, id: \.self) { icon in
                HStack(spacing: 20) {
                    Text(icon.rawValue)
                        .font(AppFonts.monoSmall.swiftUI)
                        .foregroundStyle(AppPalette.textMeta.swiftUI)
                        .frame(width: 240, alignment: .leading)
                    ForEach([12, 14, 15, 20, 40], id: \.self) { side in
                        appIconSheetGlyph(icon, side: CGFloat(side), filled: false)
                    }
                    appIconSheetGlyph(icon, side: 20, filled: true)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    private static func appIconSheetGlyph(_ icon: AppIcon, side: CGFloat, filled: Bool) -> some View {
        Group {
            if let image = icon.image(glyphSide: side, canvasSide: 40, tint: AppPalette.text, filled: filled) {
                Image(nsImage: image)
            }
        }
        .frame(width: 40, height: 40)
    }

    /// Whether RENDER_ONLY is set and does not list the stem of the file at `path`.
    @MainActor
    private static func renderOnlyLeavesOut(_ path: String) -> Bool {
        PreviewSamples.renderOnly?.contains(where: { path.hasSuffix("/\($0).png") }) == false
    }

    @MainActor
    static func render<V: View>(_ view: V, size: CGSize, autoHeight: Bool = false, to path: String) {
        // ImageRenderer can't host NSViewRepresentable-backed controls (text
        // fields, prompt editor) correctly off-screen — they render as an
        // opaque placeholder. A real (off-screen-positioned) window + the
        // classic AppKit view-snapshot API handles them properly since the
        // views get an actual window/layer to draw into.
        if renderOnlyLeavesOut(path) {
            return
        }
        let rootView = autoHeight ? AnyView(view.frame(width: size.width)) : AnyView(view.frame(width: size.width, height: size.height))
        renderView(NSHostingView(rootView: rootView), size: size, autoHeight: autoHeight, to: path)
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    @MainActor private static var didWarmUp = false

    /// The first off-screen window in the process lays its content out about 7pt narrow (the tracker
    /// list renders clipped when it is the only fixture); showing a throwaway window first avoids it.
    @MainActor
    static func warmUpFirstWindow() {
        guard !didWarmUp else { return }
        didWarmUp = true
        let window = HeadlessWindow(size: CGSize(width: 10, height: 10))
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        window.close()
    }

    @MainActor
    static func renderView(_ hostingView: NSView, size: CGSize, autoHeight: Bool = false, afterSettle: ((NSView) -> Void)? = nil, to path: String) {
        if renderOnlyLeavesOut(path) {
            return
        }
        let environment = ProcessInfo.processInfo.environment
        let scale = CGFloat(Int(environment["RENDER_SCALE"] ?? "") ?? 1)
        warmUpFirstWindow()
        hostingView.frame = NSRect(origin: .zero, size: size)

        // The fixture sits in a frame-based container, not as the window's content view. A content view's Auto Layout
        // constraints give the window a minimum size, and a hosting view nested in them (a dock panel's body) reports its
        // SwiftUI content's minimum: multi-line text wrapped at zero width. The window grew to it, so a render came out
        // taller than asked (an empty pane 898 tall for 640).
        let container = NSView(frame: hostingView.frame)
        container.addSubview(hostingView)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = container
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(Double(environment["RENDER_SETTLE"] ?? "") ?? 0.8))
        if let afterSettle {
            afterSettle(hostingView)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        if autoHeight {
            let fitting = hostingView.fittingSize
            hostingView.frame = NSRect(origin: .zero, size: CGSize(width: size.width, height: fitting.height))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        // A device-RGB bitmap keeps palette values exact at any scale; 1x keeps the system-default snapshot.
        let snapshot = scale == 1
            ? hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds)
            : NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(hostingView.bounds.width * scale),
                pixelsHigh: Int(hostingView.bounds.height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        guard let bitmap = snapshot else {
            print("RenderPreview: failed to create bitmap for \(path)")
            return
        }
        bitmap.size = hostingView.bounds.size
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        window.orderOut(nil)

        guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
            print("RenderPreview: failed to encode \(path)")
            return
        }
        do {
            try pngData.write(to: URL(fileURLWithPath: path))
            print("RenderPreview: wrote \(path)")
        } catch {
            print("RenderPreview: write failed for \(path): \(error)")
        }
    }
}
#endif
