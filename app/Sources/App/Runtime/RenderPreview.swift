import AppKit
import QuestmasterCore
import SwiftUI
import WebKit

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
        // Review switch for the avatar's gap above the banner (0, 5 or 10).
        if let gap = ProcessInfo.processInfo.environment["RENDER_AVATAR_GAP"].flatMap(Double.init) {
            TrackerListMetrics.avatarBannerGapOverride = CGFloat(gap)
        }

        // RENDER_ONLY=dashboard-motion: one height change of the list, frame by frame (dashboard-motion-NN.png), the times on stdout.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-motion") == true {
            print("dashboard-motion frames at ms: \(recordDashboardHeightChange(to: outputDir))")
            return true
        }

        // RENDER_ONLY=display-colors, RENDER_SCALE=2: every display colour (base, bright, dark) on the window background.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("display-colors") == true {
            render(displayColorSheetView(), size: displayColorSheetSize, to: "\(outputDir)/display-colors.png")
            return true
        }

        // RENDER_ONLY=pr-parity-card,pr-parity-pane,pr-parity-watcher (each file stem), RENDER_SCALE=2: the same pull requests as the Battle Report's list card, its pane and the Watcher.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("pr-parity") == true {
            let rows = pullRequestParityRows()
            render(pullRequestParityCard(rows), size: CGSize(width: 1122, height: 1), autoHeight: true, to: "\(outputDir)/pr-parity-card.png")
            render(pullRequestParityPane(rows), size: CGSize(width: DashboardLayout.paneWidth, height: 1), autoHeight: true, to: "\(outputDir)/pr-parity-pane.png")
            render(pullRequestParityWatcher(rows), size: CGSize(width: 480, height: 1), autoHeight: true, to: "\(outputDir)/pr-parity-watcher.png")
            return true
        }

        // The collapsed Battle Report card (`DashboardCardForm.collapsed`) with the v2 design's content, at the design's 1200, with the marks asked for; the same card expanded;
        // and the v2 page's list. RENDER_SCALE=1 (the design's PNGs are 1x); RENDER_ONLY takes each file stem, `collapsed-card` among them.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("collapsed-") == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("v2-") == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-card") == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-colalign") == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-artcap") == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-live") == true {
            let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1800)
            for (name, turn) in [("pondering", DashboardPreviewTurn.running), ("scrying", .scrying), ("scrying-silent", .silentScrying)] {
                render(dashboardPreviewView(cursorRowID: "qm-22345678", turn: turn, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-live-\(name).png")
            }
            return true
        }
        // The pane's keyboard cursor on a pull request, the +N, an artifact and the message field; and the page with an artifact open (the wide column) beside
        // the same page with none. RENDER_ONLY=dashboard-dock-keys, RENDER_SCALE=2.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-dock-keys") == true {
            let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1155)
            let stops: [(String, DashboardPaneStop)] = [
                ("pull-request", .pullRequest("example.com/owner/repo#97621")), ("more", .moreArtifacts), ("artifact", .artifact("/tmp/Pane layout comparison.html")),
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains(where: { $0.hasPrefix("dashboard-marks") }) == true {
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
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("dashboard-status-filters") == true {
            let size = CGSize(width: 1962, height: 1075)
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678", projectFilters: ["/p/dotfiles", "/p/questmaster"], statusFilter: [.working, .idle, .blocked, .done]), size: size, to: "\(outputDir)/dashboard-status-filters.png")
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678", projectFilters: ["/p/questmaster"], statusFilter: [.done]), size: size, to: "\(outputDir)/dashboard-status-filter-done.png")
            render(dashboardPreviewView(pageWidth: 1962, pageHeight: 1075, cursorRowID: "qm-32345678"), size: size, to: "\(outputDir)/dashboard-no-filters.png")
            return true
        }
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("dashboard-log-growth") == true {
            renderFamiliarLogGrowth(to: outputDir)
            return true
        }
        // The Log's chat bubbles: the pane mid-turn (a user and an agent bubble with code and a table, the live entry and Pondering), its receipt
        // outlines and its skeleton. RENDER_ONLY=dashboard-chat-bubbles-pane,dashboard-chat-bubbles-receipts,dashboard-chat-bubbles-skeleton (each file stem it renders), RENDER_SCALE=2.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.contains("dashboard-chat-bubbles") == true {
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
        // The page opened on a row far down a long list: the selected group stands whole in the viewport.
        if ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("dashboard-v10-reopen") == true {
            let shown = try? DashboardScrollFixture.reopen(groups: 16, workers: 4, rows: [59, 43], snapshotTo: "\(outputDir)/dashboard-v10-reopen.png")
            print("RenderPreview: reopen shows the whole group: \(String(describing: shown))")
        }
        render(dashboardPreviewView(pageWidth: 1500), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard.png")
        render(dashboardPreviewView(pageWidth: 1500, cursorRowID: "qm-22345678"), size: CGSize(width: 1500, height: 1100), to: "\(outputDir)/dashboard-master.png")
        // The v8 design frames (scale 1): the pane alone, 480 wide and as tall as the master (1155) and worker (970) frames, and the list's rows alone.
        let paneSize = CGSize(width: DashboardLayout.paneWidth, height: 1155)
        let workerPaneSize = CGSize(width: DashboardLayout.paneWidth, height: 970)
        render(dashboardPreviewView(cursorRowID: "qm-22345678", pendingSends: [.sending], designChat: true, part: .pane), size: paneSize, to: "\(outputDir)/dashboard-v8-master.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", receipts: true, pendingSends: [.sent, .sending, .held("a dialog is open")], part: .pane), size: paneSize, to: "\(outputDir)/dashboard-v8-master-overflow.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", designChat: true, part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 1305), to: "\(outputDir)/dashboard-v8-master-plain.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678-w3", part: .pane), size: workerPaneSize, to: "\(outputDir)/dashboard-v8-worker.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678-w3", workerFeedRepeats: 3, part: .pane), size: workerPaneSize, to: "\(outputDir)/dashboard-v8-worker-overflow.png")
        render(dashboardPreviewView(cursorRowID: "qm-22345678", part: .rows), size: CGSize(width: 1547, height: 800), to: "\(outputDir)/dashboard-v8-rows.png")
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
        // The master Log made readable: a table, user bubbles, replies and the live thinking entry (the before/after fixture).
        render(dashboardPreviewView(cursorRowID: "qm-22345678", readableChat: true, turn: .running, part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 1800), to: "\(outputDir)/dashboard-log-readable.png")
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
        let editRepo = TrackerEditRepo(identity: "/Users/aleksi.tuominen/Code/questmaster/.git", name: "questmaster", color: "orange")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, initialFocus: .color, colorSearch: .editCurrent, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-open.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editSession, initialFocus: .color, colorSearch: .seed("red"), dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-red.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: TrackerEditSession(sessionID: "qm-1", title: "", color: "", allowsColor: true), initialFocus: .color, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-none.png")
        let editMaster = TrackerEditSession(sessionID: "qm-1", title: "Title of the Session", color: "orange", allowsColor: true, portrait: .choosing(.cleric))
        let editWorker = TrackerEditSession(sessionID: "qm-1-w", title: "Review schema", color: "orange", allowsColor: false, portrait: .familiar(.cleric))
        render(editSheetCanvas(TrackerEditSessionSheet(session: editMaster, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-master.png")
        render(editSheetCanvas(TrackerEditSessionSheet(session: editWorker, dismiss: {}, save: { _, _, _ in true })), size: editCanvas, to: "\(outputDir)/edit-session-worker.png")
        // A master the backfill hasn't reached: no class yet, so the Random silhouette; the first cycle picks paladin.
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
        render(trackerAvatarView(state: "idle"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-avatar-idle.png")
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
        render(trackerAvatarView(state: "idle", sessionClass: "wizard"), size: CGSize(width: 340, height: 960), to: "\(outputDir)/tracker-avatar-no-avatar.png")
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
        render(attachedDotMockView(), size: CGSize(width: 340, height: 380), to: "\(outputDir)/attached-dot-mock.png")
        // 14 shells at the 600pt minimum window, the last one attached: the section stops at 175 and scrolls to it.
        render(trackerWithShellsView(extraMasters: 9, extraShells: 11, viewedShell: "qm-shell-extra-10"), size: CGSize(width: 340, height: 600), to: "\(outputDir)/tracker-shells-crowded.png")
        render(editSheetCanvas(TrackerEditRepoSheet(repo: editRepo, dismiss: {}, save: { _ in true })), size: editCanvas, to: "\(outputDir)/edit-repo.png")
        render(editSheetCanvas(TrackerEditRepoSheet(repo: editRepo, colorSearch: .seed("o"), dismiss: {}, save: { _ in true })), size: editCanvas, to: "\(outputDir)/edit-repo-open.png")
        render(confirmationView(), size: CGSize(width: 420, height: 300), autoHeight: true, to: "\(outputDir)/confirmation.png")
        renderView(shellView(size: CGSize(width: 1100, height: 700)), size: CGSize(width: 1100, height: 700), to: "\(outputDir)/shell.png")
        masterScaleSheet(outputDir)
        familiarEffectsSheet(outputDir)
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
        render(selectedSessionPanelView(), size: SelectedSessionPanel.canvasSize, to: "\(outputDir)/selected-session-panel.png")
        render(selectedSessionPanelView(withText: false), size: SelectedSessionPanel.canvasSize, to: "\(outputDir)/selected-session-panel-plain.png")
        render(selectedSessionPanelView(portrait: .master(.cleric)), size: SelectedSessionPanel.canvasSize, to: "\(outputDir)/selected-session-panel-class.png")
        render(selectedSessionPanelView(portrait: .familiar(.wizard)), size: SelectedSessionPanel.canvasSize, to: "\(outputDir)/selected-session-panel-familiar.png")
        render(selectedSessionPanelView(isShell: true), size: SelectedSessionPanel.canvasSize, to: "\(outputDir)/selected-session-panel-shell.png")
        render(familiarSlotsView(), size: CGSize(width: 1290, height: 1925), to: "\(outputDir)/familiar-slots.png")
        render(elementalEffectsView(), size: CGSize(width: 1300, height: 1), autoHeight: true, to: "\(outputDir)/elemental-effects.png")
        render(portraitNumbersView(), size: CGSize(width: 140, height: 60), to: "\(outputDir)/portrait-numbers.png")
        render(plateBandsView(), size: CGSize(width: 320, height: 800), to: "\(outputDir)/plate-bands.png")
        render(trackerCursorView(), size: CGSize(width: 320, height: 260), to: "\(outputDir)/tracker-cursor.png")
        render(hoverLooksView(), size: CGSize(width: 420, height: 230), to: "\(outputDir)/hover-looks.png")
        render(trackerColorGalleryView(), size: CGSize(width: 520, height: 740), to: "\(outputDir)/tracker-color-gallery.png")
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
        recordDockPanelAnimations(to: outputDir)
        recordSelectedSessionFade(to: outputDir)
        recordCompactingPulse(to: outputDir)
        recordRefreshSpinner(to: outputDir)
        recordTrackerAvatarMotion(to: outputDir)
        recordTrackerAvatarRound2(to: outputDir)
        AvatarSwitchTiming.runIfRequested(to: outputDir)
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

    /// One master of `classID` attached, in a store of its own: the shell's avatar fixture.
    @MainActor
    private static func masterShellStore(classID: String, state: String) -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "probe", currentTerminalSessionID: "master-0")
        let master = TrackerSession(id: "master-0", title: "Probe", repoName: "Repo", repoColor: "indigo", sessionClass: classID, agent: "claude", role: "master", state: state, parentID: "")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "repo", name: "Repo", color: "indigo", sessions: [master])])))
        return store
    }

    /// The whole window shell (tracker column, terminal, dock) laid out by the real split view,
    /// without a titlebar (the render window is borderless).
    @MainActor
    private static func shellView(size: CGSize, withStore: RuntimeStore? = nil) -> NSView {
        let store = withStore ?? trackerPreviewStore()
        let tracker = TrackerKeyboardHostingView(rootView: TrackerRootView(
            store: store,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        ))
        let terminalBody = NSView()
        terminalBody.wantsLayer = true
        terminalBody.layer?.backgroundColor = AppPalette.terminal.cgColor
        let splitView = MainSplitView(frame: NSRect(origin: .zero, size: size))
        splitView.wantsLayer = true
        splitView.layer?.backgroundColor = AppPalette.window.cgColor
        splitView.addArrangedSubview(TrackerShellView(body: tracker))
        splitView.addArrangedSubview(TerminalShellView(body: terminalBody))
        let dockColumn = DockColumnView(
            top: DockShellView(body: NSView(), model: DockChromeModel(topBar: .watcher)),
            bottom: DockShellView(body: SwiftUIDockPane(store: store, workerChatStore: WorkerChatStore(), newQuestPresenter: NewQuestSheetPresenter(), settingsPresenter: SettingsSheetPresenter()))
        )
        dockColumn.setPanels(DockPanels(bottom: true))
        splitView.addArrangedSubview(dockColumn)
        splitView.sendTerminalToBack()
        splitView.trackerVisible = true
        splitView.setDockVisible(true, animated: false)
        splitView.applyCanonicalLayout()
        return splitView
    }

    // MARK: Master scale sheet: each master's widest effect frame in the shell, and the two full companies

    private static let masterSheetClasses = ["barbarian", "bard", "cleric", "druid", "fighter", "necromancer", "paladin", "ranger", "rogue", "sorcerer", "wizard"]
    /// How long each pose plays while its art is sampled for the widest frame.
    private static let masterSheetSampleSeconds: TimeInterval = 1.6

    /// Every master's widest effect frame and the two full companies, from the whole shell: the tracker column, the terminal's edge and the
    /// dock. A master's frame is the live avatar at the moment its visible art spans widest, over every pose it plays. Named by
    /// RENDER_ONLY=master-scale-sheet; writes `master-scale-sheet.png` and one PNG per shot.
    @MainActor
    private static func masterScaleSheet(_ outputDir: String) {
        guard ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("master-scale-sheet") == true else {
            return
        }
        warmUpFirstWindow()
        var cells: [(label: String, image: CGImage, guides: [CGFloat])] = []
        for classID in masterSheetClasses {
            guard let shot = masterSheetWidestShot(classID: classID) else {
                print("MASTER-SCALE \(classID): no art to shoot")
                continue
            }
            print("MASTER-SCALE \(classID): widest \(shot.pose), art \(String(format: "%.1f", shot.span)) pt wide, \(String(format: "%.1f", shot.overflow)) pt past the slot's sides")
            cells.append(("\(classID) · \(shot.pose)", shot.image, shot.guides))
            masterSheetWritePNG(shot.image, to: "\(outputDir)/master-scale-\(classID).png")
        }
        masterSheetWriteSheet(cells, columns: 4, to: "\(outputDir)/master-scale-sheet.png", legend: "Dashed white: the tracker column's right edge. Dotted teal: the slot's sides. Art past the dotted lines is outside the slot; past the dashed line, it is over the terminal.")
    }

    /// The whole shell with `store`, shown and laid out, and the attached master's avatar in it.
    @MainActor
    private static func masterSheetShell(store: RuntimeStore) -> (window: HeadlessWindow, split: MainSplitView, avatar: TrackerAvatarView)? {
        let size = CGSize(width: 1100, height: 700)
        guard let split = shellView(size: size, withStore: store) as? MainSplitView else {
            return nil
        }
        let window = HeadlessWindow(size: size, scale: 2)
        window.contentView = split
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let avatar = masterSheetViews(split).compactMap({ $0 as? TrackerAvatarView }).first else {
            window.orderOut(nil)
            return nil
        }
        return (window, split, avatar)
    }

    @MainActor
    private static func masterSheetViews(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { masterSheetViews($0) }
    }

    /// The master's widest frame: over every pose it plays, the sample at which its visible art spans widest, cropped as the shot.
    @MainActor
    private static func masterSheetWidestShot(classID: String) -> (image: CGImage, pose: String, span: CGFloat, overflow: CGFloat, guides: [CGFloat])? {
        guard let sprites = TrackerAvatarSprites.bundled()[classID],
              let shell = masterSheetShell(store: masterShellStore(classID: classID, state: "working")),
              let column = shell.split.subviews.compactMap({ $0 as? TrackerShellView }).first else {
            return nil
        }
        defer { shell.window.orderOut(nil) }
        var cache: [ObjectIdentifier: (columns: ClosedRange<Int>, rows: ClosedRange<Int>)] = [:]
        // The art's reach past the slot's two sides, in points: the frame that reaches furthest past them is the widest.
        let slotWidth = TrackerAvatarMetrics.slotWidth
        var best: (image: CGImage, pose: String, span: CGFloat, overflow: CGFloat)?
        for pose in TrackerAvatarPose.masterPoses where sprites.animation.animation(for: pose) != nil {
            shell.avatar.configure(pose: pose, beat: 0, finish: nil, enter: nil, reduceMotion: false)
            let began = Date()
            while Date().timeIntervalSince(began) < masterSheetSampleSeconds {
                RunLoop.current.run(until: Date().addingTimeInterval(1.0 / 30))
                guard let reach = masterSheetReach(of: shell.avatar, cache: &cache) else {
                    continue
                }
                let overflow = max(0, -reach.minX) + max(0, reach.maxX - slotWidth)
                // Overflow first; a master whose art stays in its slot still takes its widest sample.
                guard (overflow, reach.width) > (best?.overflow ?? -1, best?.span ?? -1), let image = masterSheetCapture(shell.split) else {
                    continue
                }
                best = (image, pose.resourceName, reach.width, overflow)
            }
        }
        guard let best, let cropped = masterSheetCrop(best.image, avatar: shell.avatar, in: shell.split, column: column) else {
            return nil
        }
        return (cropped.image, best.pose, best.span, best.overflow, cropped.guides)
    }

    /// The horizontal span, in points and in the avatar's own coordinates, of the art it shows now: the opaque pixels of each shown layer's
    /// presentation, placed by the layers' frames.
    @MainActor
    private static func masterSheetReach(of avatar: TrackerAvatarView, cache: inout [ObjectIdentifier: (columns: ClosedRange<Int>, rows: ClosedRange<Int>)]) -> CGRect? {
        guard let root = avatar.layer else {
            return nil
        }
        var reach: CGRect?
        func visit(_ layer: CALayer, parent: CGPoint) {
            let shown = layer.presentation() ?? layer
            guard !shown.isHidden, shown.opacity > 0 else {
                return
            }
            let origin = CGPoint(x: parent.x + shown.frame.minX, y: parent.y + shown.frame.minY)
            if let contents = shown.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                let image = contents as! CGImage
                let key = ObjectIdentifier(image)
                if cache[key] == nil, let columns = TrackerAvatarSprites.opaqueColumns(of: image), let rows = TrackerAvatarSprites.opaqueRows(of: image) {
                    cache[key] = (columns, rows)
                }
                if let opaque = cache[key] {
                    let sx = shown.bounds.width / CGFloat(image.width)
                    let sy = shown.bounds.height / CGFloat(image.height)
                    let box = CGRect(
                        x: origin.x + CGFloat(opaque.columns.lowerBound) * sx,
                        y: origin.y + shown.bounds.height - CGFloat(opaque.rows.upperBound + 1) * sy,
                        width: CGFloat(opaque.columns.count) * sx,
                        height: CGFloat(opaque.rows.count) * sy
                    )
                    reach = reach?.union(box) ?? box
                }
            }
            for child in shown.sublayers ?? [] {
                visit(child, parent: origin)
            }
        }
        for child in root.sublayers ?? [] {
            visit(child, parent: .zero)
        }
        return reach
    }

    /// The whole shell as its layers look now, at their presentation values, at 2x.
    @MainActor
    private static func masterSheetCapture(_ split: NSView) -> CGImage? {
        guard let layer = split.layer else {
            return nil
        }
        let scale: CGFloat = 2
        guard let context = CGContext(
            data: nil, width: Int(split.bounds.width * scale), height: Int(split.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .none
        context.scaleBy(x: scale, y: scale)
        (layer.presentation() ?? layer).render(in: context)
        return context.makeImage()
    }

    /// The shot cropped to the avatar's column and its edge into the terminal: from the window's left edge to 90 pt past the column's right
    /// edge, and from 60 pt under the avatar's sole to 130 pt above its top. With the x positions, in points, of the guides the sheet draws:
    /// the slot's two sides and the column's right edge.
    @MainActor
    private static func masterSheetCrop(_ image: CGImage, avatar: TrackerAvatarView, in split: NSView, column: NSView) -> (image: CGImage, guides: [CGFloat])? {
        let scale = CGFloat(image.width) / split.bounds.width
        let frame = avatar.convert(avatar.bounds, to: split)
        let columnRight = column.convert(column.bounds, to: split).maxX
        let right = min(split.bounds.width, columnRight + 90)
        let bottom = max(0, frame.minY - 60)
        let top = min(split.bounds.height, frame.maxY + 130)
        guard let cropped = image.cropping(to: CGRect(x: 0, y: (split.bounds.height - top) * scale, width: right * scale, height: (top - bottom) * scale)) else {
            return nil
        }
        return (cropped, [frame.minX, frame.maxX, columnRight])
    }

    /// The cells in rows of `columns`, each labelled above, with its guides drawn over it, on the window colour, as one PNG. The guides are
    /// the column's right edge, dashed, and the slot's sides, dotted; a legend sits under the last row.
    @MainActor
    private static func masterSheetWriteSheet(_ cells: [(label: String, image: CGImage, guides: [CGFloat])], columns: Int, to path: String, legend: String) {
        let gap: CGFloat = 24
        let labelHeight: CGFloat = 44
        let legendHeight: CGFloat = 56
        let cellWidth = CGFloat(cells.map(\.image.width).max() ?? 0)
        let cellHeight = CGFloat(cells.map(\.image.height).max() ?? 0)
        let rows = (cells.count + columns - 1) / columns
        let width = CGFloat(columns) * cellWidth + CGFloat(columns + 1) * gap
        let height = CGFloat(rows) * (cellHeight + labelHeight + gap) + gap + legendHeight
        guard let context = CGContext(
            data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return
        }
        context.setFillColor(AppPalette.window.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let labelAttributes: [NSAttributedString.Key: Any] = [.font: AppFonts.monoSmall, .foregroundColor: AppPalette.text]
        for (index, cell) in cells.enumerated() {
            let left = gap + CGFloat(index % columns) * (cellWidth + gap)
            let top = height - gap - CGFloat(index / columns) * (cellHeight + labelHeight + gap) - labelHeight
            let bottom = top - CGFloat(cell.image.height)
            context.draw(cell.image, in: CGRect(x: left, y: bottom, width: CGFloat(cell.image.width), height: CGFloat(cell.image.height)))
            // Each guide is in points from the crop's left edge; the cell is at 2x, so each point is two pixels.
            for (guideIndex, guide) in cell.guides.enumerated() {
                let x = left + guide * 2
                context.setLineWidth(2)
                context.setStrokeColor(guideIndex == cell.guides.count - 1 ? NSColor.white.cgColor : NSColor.systemTeal.cgColor)
                context.setLineDash(phase: 0, lengths: guideIndex == cell.guides.count - 1 ? [10, 6] : [2, 4])
                context.move(to: CGPoint(x: x, y: bottom))
                context.addLine(to: CGPoint(x: x, y: top + labelHeight))
                context.strokePath()
            }
            (cell.label as NSString).draw(at: NSPoint(x: left, y: top + 14), withAttributes: labelAttributes)
        }
        (legend
            as NSString).draw(at: NSPoint(x: gap, y: gap), withAttributes: labelAttributes)
        NSGraphicsContext.restoreGraphicsState()
        if let image = context.makeImage() {
            masterSheetWritePNG(image, to: path)
        }
    }

    private static func masterSheetWritePNG(_ image: CGImage, to path: String) {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("RenderPreview: wrote \(path)")
    }

    // MARK: Familiar effects sheet: the round-2 poses alone in the worker slot, and a company with effects

    /// The round-2 familiars and the poses whose effects changed, in the order of the sheet.
    private static let familiarEffectPicks: [(classID: String, familiar: String, poses: [TrackerAvatarPose])] = [
        ("fighter", "War Hound", [.working, .callingOut, .bow]),
        ("paladin", "Animated Armour", [.working, .callingOut]),
        ("necromancer", "Skeleton", [.working]),
        ("druid", "Treant", [.working]),
        ("cleric", "Light Spirit", [.pondering, .working]),
        ("rogue", "Shadow", [.pondering]),
        ("bard", "Imp", [.idle, .working, .bow]),
        ("ranger", "Hawk", [.working]),
        ("wizard", "Fire Elemental", [.pondering]),
        ("sorcerer", "Lightning Elemental", [.pondering]),
    ]
    private static let familiarSheetMargin: CGFloat = 40

    /// Each changed familiar pose alone in the worker slot, at the frame where its art covers the most area. Named by
    /// RENDER_ONLY=familiar-effects-sheet; writes `familiar-effects-sheet.png`.
    @MainActor
    private static func familiarEffectsSheet(_ outputDir: String) {
        guard ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("familiar-effects-sheet") == true else {
            return
        }
        warmUpFirstWindow()
        var cells: [(label: String, image: CGImage, guides: [CGFloat])] = []
        for pick in familiarEffectPicks {
            for pose in pick.poses {
                guard let image = familiarPoseShot(classID: pick.classID, pose: pose) else {
                    print("FAMILIAR-FX \(pick.classID) \(pose.resourceName): no shot")
                    continue
                }
                print("FAMILIAR-FX \(pick.classID) \(pose.resourceName): shot")
                cells.append(("\(pick.classID) · \(pick.familiar) · \(pose.resourceName)", image, []))
            }
        }
        masterSheetWriteSheet(cells, columns: 4, to: "\(outputDir)/familiar-effects-sheet.png", legend: "Each cell: a round-2 familiar alone in the worker slot at the frame where its art covers the most area.")
    }

    /// One familiar alone in the worker slot at `pose`, sampled over the pose for the frame where its visible art covers the most area.
    @MainActor
    private static func familiarPoseShot(classID: String, pose: TrackerAvatarPose) -> CGImage? {
        guard let sprites = TrackerAvatarSprites.bundledFamiliars()[classID], sprites.animation.animation(for: pose) != nil else {
            return nil
        }
        let slot = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let margin = familiarSheetMargin
        let view = TrackerAvatarView(frame: NSRect(x: margin, y: margin, width: slot.width, height: slot.height))
        view.sprites = sprites
        view.scale = sprites.pixelPoints
        let container = NSView(frame: NSRect(origin: .zero, size: CGSize(width: slot.width + 2 * margin, height: slot.height + 2 * margin)))
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        container.addSubview(view)
        let window = HeadlessWindow(size: container.frame.size, scale: 2)
        window.contentView = container
        window.show()
        defer { window.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        view.configure(pose: pose, beat: 0, finish: nil, enter: nil, reduceMotion: false)
        var cache: [ObjectIdentifier: (columns: ClosedRange<Int>, rows: ClosedRange<Int>)] = [:]
        var best: (image: CGImage, area: CGFloat)?
        let began = Date()
        while Date().timeIntervalSince(began) < masterSheetSampleSeconds {
            RunLoop.current.run(until: Date().addingTimeInterval(1.0 / 30))
            guard let reach = masterSheetReach(of: view, cache: &cache) else {
                continue
            }
            let area = reach.width * reach.height
            guard area > (best?.area ?? -1), let image = masterSheetCapture(container) else {
                continue
            }
            best = (image, area)
        }
        return best?.image
    }

    /// Artifact rows at rest, under the pointer, on the keyboard cursor, and a missing file under the pointer. The
    /// hover look is passed in, as `stateRow` would draw it.
    private static func artifactHoverView() -> some View {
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
    private static func dockBarView(_ fixture: DockBarFixture) -> NSView {
        switch fixture {
        case .viewer:
            let model = DockChromeModel(topBar: .make(mode: .artifacts, artifactRoute: .viewer, artifactTitle: "Quest log mock", logAttached: false))
            return DockShellView(body: NSHostingView(rootView: artifactViewerView(lightDocument: false)), model: model)
        case .workerChat:
            let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
            return DockShellView(body: NSHostingView(rootView: workerChatView()), model: model)
        case .workerChatEmpty:
            // A master whose workers' logs were read and had nothing in them.
            let store = WorkerChatStore()
            if let request = store.sync(selectedSessionID: "m", sessions: [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")], isVisible: true) {
                _ = store.receive(WorkerFeedPayload(), for: request)
            }
            let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
            return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true).background(AppPalette.panel.swiftUI)), model: model)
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
    private static func watcherDesignRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97612, title: "fix(agent-f): Support independent Edition suggestion field decisions", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 1250, deletions: 540, watchers: []),
            WatcherFixture(number: 97612, title: "fix(agent-f): Support independent Edition suggestion field decisions", state: "open", draft: true, review: "none", ci: "none", additions: 1250, deletions: 540, watchers: ["w1"]),
            WatcherFixture(number: 97613, title: "fix(agent-f): Update dependency versions for stability", state: "open", draft: true, review: "approved", ci: "none", additions: 980, deletions: 320, watchers: ["w2", "w1", "w5", "w6", "w3", "w4"]),
            WatcherFixture(number: 97614, title: "feat(agent-f): Introduce new logging features", state: "merged", draft: false, review: "review_required", ci: "pending", additions: 760, deletions: 200, watchers: ["w3"]),
            WatcherFixture(number: 97615, title: "fix(agent-f): Resolve memory leak issue", state: "closed", draft: false, review: "approved", ci: "success", additions: 1400, deletions: 600, watchers: ["w2"]),
            WatcherFixture(number: 97616, title: "chore(agent-f): Refactor codebase for better readability", state: "closed", draft: false, review: "changes_requested", ci: "none", additions: 500, deletions: 150, watchers: ["w4"]),
        ])
    }

    /// Rows watched by none, one, two, four and six workers, with and without an author: the counts a row can show.
    @MainActor
    private static func watcherCountRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97620, title: "fix(agent-f): Add retry to the sync job", state: "open", draft: false, review: "none", ci: "none", additions: 120, deletions: 30, watchers: []),
            WatcherFixture(number: 97621, title: "fix(agent-f): Tighten the cache key", state: "open", draft: false, review: "review_required", ci: "success", additions: 240, deletions: 80, watchers: ["w1"]),
            WatcherFixture(number: 97622, title: "feat(agent-f): Add the export button", state: "open", draft: true, review: "approved", ci: "pending", additions: 410, deletions: 25, watchers: ["w1", "w2"], author: nil),
            WatcherFixture(number: 97623, title: "fix(agent-f): Keep the session list in order", state: "merged", draft: false, review: "approved", ci: "success", additions: 66, deletions: 12, watchers: ["w1", "w2", "w3", "w4"]),
            WatcherFixture(number: 97624, title: "chore(agent-f): Split the watcher module", state: "closed", draft: false, review: "changes_requested", ci: "failure", additions: 900, deletions: 640, watchers: ["w1", "w2", "w3", "w4", "w5", "w6"]),
        ])
    }

    /// Each review state the row's glyph draws: approved, commented (with a stack, with none), waiting, changes requested,
    /// and a stale commented row, which takes its look's icon colour instead of the bubble's grey.
    @MainActor
    private static func watcherReviewRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97630, title: "fix(agent-f): Approved and merged next", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"]),
            WatcherFixture(number: 97631, title: "fix(agent-f): Reviewer left comments", state: "open", draft: false, review: "commented", ci: "success", additions: 88, deletions: 31, watchers: ["w2", "w3"]),
            WatcherFixture(number: 97632, title: "fix(agent-f): Commented on by someone outside the team", state: "open", draft: false, review: "commented", ci: "none", additions: 14, deletions: 2, watchers: [], author: nil),
            WatcherFixture(number: 97633, title: "fix(agent-f): Waiting for a review", state: "open", draft: false, review: "review_required", ci: "pending", additions: 300, deletions: 40, watchers: ["w4"]),
            WatcherFixture(number: 97634, title: "fix(agent-f): Changes requested", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 210, deletions: 70, watchers: ["w5"]),
            WatcherFixture(number: 97635, title: "fix(agent-f): Stale commented review", state: "open", draft: false, review: "commented", ci: "none", additions: 36, deletions: 4, watchers: ["w6"], stale: true),
        ])
    }

    /// An open and a draft PR with merge conflicts beside a closed one, so the conflict ring and the closed glyph compare.
    @MainActor
    private static func watcherConflictRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97650, title: "fix(agent-f): Open, no conflicts", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"]),
            WatcherFixture(number: 97651, title: "fix(agent-f): Open with merge conflicts", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w1"], conflicts: true),
            WatcherFixture(number: 97652, title: "fix(agent-f): Draft with merge conflicts", state: "open", draft: true, review: "review_required", ci: "pending", additions: 14, deletions: 2, watchers: ["w2"], conflicts: true),
            WatcherFixture(number: 97653, title: "fix(agent-f): Conflicts and changes requested", state: "open", draft: false, review: "changes_requested", ci: "failure", additions: 210, deletions: 70, watchers: ["w3"], conflicts: true),
            WatcherFixture(number: 97654, title: "fix(agent-f): Closed without merging", state: "closed", draft: false, review: "changes_requested", ci: "failure", additions: 88, deletions: 31, watchers: ["w4"]),
        ])
    }

    /// A just-watched PR the daemon hasn't polled yet, one with one watcher and one with several, under a loaded row.
    @MainActor
    private static func watcherLoadingRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97660, title: "", state: "open", draft: false, review: "none", ci: "none", additions: 0, deletions: 0, watchers: ["w1"], loading: true),
            WatcherFixture(number: 97661, title: "", state: "open", draft: false, review: "none", ci: "none", additions: 0, deletions: 0, watchers: ["w2", "w3"], loading: true),
            WatcherFixture(number: 97662, title: "fix(agent-f): Already polled", state: "open", draft: false, review: "approved", ci: "success", additions: 52, deletions: 9, watchers: ["w4"]),
        ])
    }

    /// A row whose author and watcher title are both too long for the panel: the author truncates last, the title first.
    @MainActor
    private static func watcherSqueezeRows() -> [PullRequestDisplayRow] {
        watcherRows([
            WatcherFixture(number: 97640, title: "fix(agent-f): Keep the counters readable when the row is narrow", state: "open", draft: false, review: "commented", ci: "success", additions: 1250, deletions: 540, watchers: ["w1"], author: "example-author-with-a-long-login"),
        ])
    }

    /// The fixtures as rows of a master with six workers. Each row is made alone, so the store's sort can't reorder them.
    @MainActor
    private static func watcherRows(_ fixtures: [WatcherFixture]) -> [PullRequestDisplayRow] {
        let sessions = [
            TrackerSession(id: "m", title: "Ship watcher", repoName: "Repo", agent: "claude", role: "master"),
            TrackerSession(id: "w1", title: "Implement ABC-123", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"),
            TrackerSession(id: "w2", title: "Fix UI Bug", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
            TrackerSession(id: "w3", title: "Review API", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"),
            TrackerSession(id: "w4", title: "Update Docs", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"),
            TrackerSession(id: "w5", title: "Refactor logs", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
            TrackerSession(id: "w6", title: "Write tests", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
        ]
        return fixtures.map { fixture -> PullRequestDisplayRow in
            var status: [String: Any] = [
                "title": fixture.title, "url": "https://github.com/owner/repo/pull/\(fixture.number)", "state": fixture.state, "draft": fixture.draft,
                "review": fixture.review, "ci": fixture.ci, "additions": fixture.additions, "deletions": fixture.deletions, "stale": fixture.stale, "conflicts": fixture.conflicts,
            ]
            status["author"] = fixture.author
            var object: [String: Any] = [
                "key": "github.com/owner/repo#\(fixture.number)-\(fixture.state)-\(fixture.draft)", "host": "github.com", "owner": "Owner", "repo": "Repo", "number": fixture.number,
                "watchers": fixture.watchers.map { ["session_id": $0, "added_at": "2026-10-20T00:00:00Z"] },
            ]
            if !fixture.loading { object["status"] = status }
            let row = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
            return PullRequestDisplayRow.make(from: [row], selectedSessionID: "m", sessions: sessions)[0]
        }
    }

    /// The design's rows at the panel's list width (480), `highlight` (an index) on the cursor, for diffing against the SVG.
    @MainActor
    private static func watcherRowsView(highlight: Int?, rows: [PullRequestDisplayRow]) -> some View {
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
    private static func pullRequestItemView() -> some View {
        let sessions = [
            TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master"),
            TrackerSession(id: "w", title: "worker-name", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"),
        ]
        let object: [String: Any] = [
            "key": "github.com/owner/repo#97612", "host": "github.com", "owner": "Owner", "repo": "Repo", "number": 97612,
            "watchers": [["session_id": "w", "added_at": "2026-10-20T00:00:00Z"]],
            "status": [
                "title": "fix(agent-f): Support independent Edition suggestion field decisions - #97612", "url": "https://github.com/owner/repo/pull/97612",
                "state": "open", "draft": false, "review": "approved", "ci": "none", "additions": 1250, "deletions": 540, "comments": 20, "stale": false,
            ] as [String: Any],
        ]
        let row = try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
        let display = PullRequestDisplayRow.make(from: [row], selectedSessionID: "m", sessions: sessions)[0]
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
    private static func dockSplitView(bottom: DockSplitBottom?, top: Bool = true, focus: DockPanel?) -> NSView {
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
            bottomShell = DockShellView(
                body: NSHostingView(rootView: workerChatView()),
                model: DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
            )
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

    /// The selected-session panel's class icon fading in as the attached session changes, sampled frame by frame: the
    /// paladin's icon, then the wizard's. Ends past the fade so the last frames are the settled icon.
    @MainActor
    private static func recordSelectedSessionFade(to dir: String) {
        let size = SelectedSessionPanel.canvasSize
        let model = SelectedSessionPanelFadeModel(SelectedSessionPanelContent(
            title: "Improve fuzzy search ranking", id: "qm-1789532989", projectName: "Questmaster",
            projectColor: NSColor(hex: 0x7A7AF0), portrait: .master(.paladin)
        ))
        let host = NSHostingView(rootView: SelectedSessionPanelFadeHarness(model: model).background(AppPalette.window.swiftUI))
        // The fade is Core Animation's, so the frames are its presentation layers, captured from a plain (non-flipped) container.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        container.addSubview(host)
        recordAnimation("selected-session-fade-gif", root: container, size: size, crop: CGRect(origin: .zero, size: size), duration: (MotionStep.standard.seconds + 0.12) * Motion.slowdown, capturesLayers: true, to: dir) {
            model.content = SelectedSessionPanelContent(
                title: "Wire up the worker chat", id: "qm-1789533001", projectName: "Questmaster",
                projectColor: NSColor(hex: 0x7A7AF0), portrait: .master(.wizard)
            )
        }
    }

    /// A panel coming and going while the other grows or shrinks, as `DockColumnView` runs it, sampled frame by frame.
    @MainActor
    private static func recordDockPanelAnimations(to dir: String) {
        let size = CGSize(width: 520, height: 900)
        let whole = CGRect(origin: .zero, size: size)
        let slow = Motion.slowdown
        let duration = (MotionStep.standard.seconds + 0.12) * slow
        func record(_ name: String, from: DockPanels, to: DockPanels) {
            let (canvas, column) = dockSplitCanvas(bottom: from.bottom ? .artifacts : nil, top: from.top, focus: nil)
            column.setPanels(from)
            recordAnimation(name, root: canvas, size: size, crop: whole, duration: duration, to: dir) {
                column.setPanels(to, animated: true)
            }
        }
        record("dock-panel-top-show-gif", from: DockPanels(bottom: true), to: DockPanels(top: true, bottom: true))
        record("dock-panel-top-hide-gif", from: DockPanels(top: true, bottom: true), to: DockPanels(bottom: true))
        record("dock-panel-bottom-hide-gif", from: DockPanels(top: true, bottom: true), to: DockPanels(top: true))
    }


    /// The Watcher title bar at rest and while a refresh spins its mark: the presentation layers sampled over one
    /// turn of the spinner (the offscreen snapshot can't see Core Animation's own animation), as a contact sheet in slow
    /// motion and a GIF at real speed. Only runs when RENDER_ONLY names `watcher-refresh-spinner`.
    @MainActor
    private static func recordRefreshSpinner(to dir: String) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RENDER_ONLY"]?.split(separator: ",").contains("watcher-refresh-spinner") == true else {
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

    /// A (non-flipped) view as Core Animation is showing it right now: its presentation layers rendered into a bitmap,
    /// cropped to `rect` in points from the top left.
    @MainActor
    private static func captureLayers(of root: NSView, scale: CGFloat, rect: CGRect? = nil) -> CGImage? {
        let rect = rect ?? root.bounds
        guard let layer = root.layer,
              let context = CGContext(
                data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        // The layer and the bitmap both run y up, so only the crop's origin flips.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -(root.bounds.height - rect.maxY))
        (layer.presentation() ?? layer).render(in: context)
        return context.makeImage()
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
    private static func dockFrameView(focused: Bool) -> NSView {
        let dock = DockShellView(body: SwiftUIDockPane(store: trackerPreviewStore(), workerChatStore: WorkerChatStore(), newQuestPresenter: NewQuestSheetPresenter(), settingsPresenter: SettingsSheetPresenter()))
        dock.setFocused(focused)
        dock.frame = NSRect(x: 20, y: 20, width: 344, height: 400)
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        container.addSubview(dock)
        return container
    }

    /// The full window shell with the action bar header over the terminal column, with either side card hidden.
    @MainActor
    private static func shellWithHeaderView(size: CGSize, trackerVisible: Bool, dockVisible: Bool) -> NSView {
        let splitView = shellView(size: size) as! MainSplitView
        let header = ActionBarShellView()
        header.update(
            navigation: AppNavigationState(focusedRegion: .terminal, trackerVisible: trackerVisible, dockVisible: dockVisible),
            dockPanels: DockPanels(bottom: dockVisible),
            dockContentMode: .artifacts
        )
        splitView.setHeader(header)
        splitView.trackerVisible = trackerVisible
        splitView.setDockVisible(dockVisible, animated: false)
        splitView.applyCanonicalLayout()
        return ShellRootContainerView(splitView: splitView)
    }

    /// Six buttons in a row, each state at rest and under the pointer: a recessed button, an active (raised) one and a toggle
    /// that is on. The pointer comes from `startsHovered`, as a render has no mouse.
    private static let actionBarButtonStatesWidth = 6 * ActionBarMetrics.buttonSize + 5 * ActionBarMetrics.groupGap + 2 * ActionBarMetrics.endInset

    @MainActor
    private static func actionBarButtonStatesView() -> some View {
        let recessed = ActionBarButtonSpec(icon: .questLogScroll, tooltip: "", action: {})
        let active = ActionBarButtonSpec(icon: .workerLogConversation, tooltip: "", isActive: true, action: {})
        let on = ActionBarButtonSpec(icon: .keepAwakeBolt, tooltip: "", isOn: true, action: {})
        return HStack(spacing: ActionBarMetrics.groupGap) {
            ActionBarButton(spec: recessed)
            ActionBarButton(spec: recessed, startsHovered: true)
            ActionBarButton(spec: active)
            ActionBarButton(spec: active, startsHovered: true)
            ActionBarButton(spec: on)
            ActionBarButton(spec: on, startsHovered: true)
        }
        .padding(.horizontal, ActionBarMetrics.endInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.panel.swiftUI)
    }

    /// The header alone, filling its frame as the split view gives it one.
    @MainActor
    private static func actionBarHeaderView(
        trackerVisible: Bool = true,
        caffeineActive: Bool = true,
        dockPanels: DockPanels = DockPanels(top: true, bottom: true),
        dashboardOpen: Bool = false,
        dashboard: DashboardStore? = nil
    ) -> NSView {
        let header = ActionBarShellView()
        header.dashboard = dashboard
        header.update(
            navigation: AppNavigationState(focusedRegion: .terminal, trackerVisible: trackerVisible, dockVisible: dockPanels.top || dockPanels.bottom),
            dockPanels: dockPanels,
            dockContentMode: .workerChat,
            isDashboardOpen: dashboardOpen
        )
        header.updateCaffeine(caffeineActive)
        return header
    }

    /// A page with every status the tally names, for the header's tally renders.
    @MainActor
    private static func actionBarTallyStore() -> DashboardStore {
        let store = DashboardStore()
        let states = ["working", "working", "working", "done", "blocked", "needs_input", "error", "idle", "idle", "stopped"]
        let sessions = states.enumerated().map { index, state in
            TrackerSession(
                id: "qm-4000000\(index)", title: "Session \(index)", repoIdentity: "/p/sample", repoName: "Sample", agent: "claude",
                role: "master", state: state
            )
        }
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "r", sessions: sessions)], projects: [], quests: [], isVisible: true)
        return store
    }

    @MainActor
    private static func workerReturnHeaderView() -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        let header = actionBarHeaderView()
        let terminal = TerminalShellView(body: NSView())
        terminal.setReturnToMasterVisible(true)
        // As in MainSplitView, the header covers anything sliding up behind it.
        for view in [terminal, header] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: ActionBarMetrics.height),
            terminal.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Space.item),
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    /// A compacting master's portrait over two pulses, a frame every 1/20 s, from Core Animation's presentation layers
    /// (`<dir>/compacting-pulse-frames/NNN.png`). Only runs when RENDER_ONLY names `compacting-pulse`.
    @MainActor
    private static func recordCompactingPulse(to dir: String) {
        let size = CGSize(width: 340, height: 380)
        let host = NSHostingView(rootView: nameplateFixtureView(role: "circles-compacting").frame(width: size.width, height: size.height))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        container.addSubview(host)
        recordAnimation("compacting-pulse", root: container, size: size, crop: CGRect(x: 10, y: 60, width: 160, height: 100), duration: 2 * TrackerCompactingOverlay.pulsePeriod, fps: 20, capturesLayers: true, to: dir) {}
    }

    @MainActor
    private static func recordWorkerReturnMotion(to outputDir: String) {
        let name = "worker-return-motion"
        guard ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains(Substring(name)) == true else {
            return
        }
        let root = workerReturnHeaderView()
        guard let terminal = root.subviews.compactMap({ $0 as? TerminalShellView }).first else {
            return
        }
        terminal.setReturnToMasterVisible(false)
        let size = CGSize(width: 631, height: 110)
        recordAnimation(name, root: root, size: size, crop: CGRect(origin: .zero, size: size), duration: 4 * Motion.duration(.standard), capturesLayers: true, to: outputDir) {
            terminal.setReturnToMasterVisible(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 * Motion.duration(.standard)) {
                terminal.setReturnToMasterVisible(false)
            }
        }
    }

    @MainActor
    private static func workerChatStore(rounds: Int = 0, entryLimit: Int? = nil) -> (WorkerChatStore, WorkerFeedRequest?) {
        let store = WorkerChatStore()
        let tracker = [
            TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master"),
            TrackerSession(id: "w1", title: "Implement ABC-123", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"),
            TrackerSession(id: "w2", title: "Fix UI Bug", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
            TrackerSession(id: "w3", title: "A worker title that is far too long", repoName: "Repo", agent: "pi", role: "worker", parentID: "m"),
        ]
        let request = store.sync(selectedSessionID: "m", sessions: tracker, isVisible: true)
        var entries = [
            entry(20, 0, "w1", "status", "working"),
            entry(20, 5, "w1", "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 9, "w2", "status", "working"),
            entry(22, 1, "w2", "say", "I see the problem. I will spin two sub-agents to debug the problem to see why the first round did not fix the issue. I will report back to the master as instructed."),
            entry(22, 20, "w1", "action", "Bash"), entry(22, 21, "w1", "action", "Edit"), entry(22, 22, "w1", "action", "Bash"),
            entry(22, 23, "w3", "action", "Read"),
            entry(25, 40, "w1", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(31, 2, "w2", "report", "The fix is in and the tests pass."),
            entry(31, 3, "w2", "status", "done"),
            entry(31, 9, "w3", "status", "blocked"),
            entry(31, 10, "w3", "guard", "pkill node", reason: "process-kill"),
        ]
        for round in 0..<rounds {
            entries.append(entry(40 + round, 1, "w2", "say", "Round \(round): a long narration line that wraps across several rows of the dock so the feed has to measure every wrapped row correctly."))
        }
        if let entryLimit {
            entries = Array(entries.prefix(entryLimit))
        }
        if let request {
            _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        }
        return (store, request)
    }

    /// Ticks `actions` by their dropdown rows, so a fixture keeps its ticks when a box is added.
    @MainActor
    private static func tick(_ actions: [WorkerLogAction], in store: WorkerChatStore) {
        actions.compactMap(WorkerLogAction.allCases.firstIndex(of:)).forEach(store.toggleAction)
    }

    private static func entry(_ minute: Int, _ second: Int, _ worker: String, _ kind: String, _ text: String, reason: String? = nil) -> WorkerFeedEntry {
        WorkerFeedEntry(timestamp: String(format: "2026-10-07T08:%02d:%02dZ", minute, second), workerID: worker, kind: kind, text: text, reason: reason)
    }

    /// The worker log as `Worker Chat.png` draws it: four workers under one master, the Action filter on Message,
    /// Status and Cast, and the All tab selected. With more `workers` the extra ones are named "Worker 06" on.
    @MainActor
    private static func workerLogStore(workers: Int = 4, filtered: Bool = true, familiars: Bool = false, health: Double? = nil, tui: Bool = false, classID: String = "wizard") -> WorkerChatStore {
        let store = WorkerChatStore()
        let named = [("Fix UI Bug", "claude"), ("Implement-ABC-123", "codex"), ("Review API", "codex"), ("Add Tests", "claude"), ("Update Docs", "codex")]
        let tracker = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
            + (1...workers).map { index in
                let (title, agent) = index <= named.count ? named[index - 1] : (String(format: "Worker %02d", index), index.isMultiple(of: 2) ? "claude" : "codex")
                // With familiars the workers are wizards in different states, so the sprites play their poses.
                let states = ["working", "idle", "done", "blocked", "working"]
                return TrackerSession(
                    id: "w\(index)", title: title, repoName: "Repo", sessionClass: familiars ? classID : "", agent: agent, role: "worker",
                    state: familiars ? states[(index - 1) % states.count] : "idle", parentID: "m",
                    elapsedSince: familiars ? Date().addingTimeInterval(-776) : nil, healthScore: health,
                    mode: tui && index == 1 ? "tui" : "", model: familiars ? "claude-haiku-5-5" : "", reasoningEffort: familiars ? "max" : ""
                )
            }
        guard let request = store.sync(selectedSessionID: "m", sessions: tracker, isVisible: true) else {
            return store
        }
        let entries = [
            entry(20, 0, "w2", "status", "working"),
            entry(20, 5, "w2", "say", "Understood. I will start by looking at the ticket and the related files."),
            entry(20, 9, "w1", "status", "working"),
            entry(20, 12, "w1", "action", "Bash"),
            entry(21, 1, "w1", "say", "I see the problem. I will spin two sub-agents to debug the problem to see why the first round did not fix the issue."),
            entry(21, 5, "w1", "summon", "Explore"),
            entry(21, 8, "w1", "summon", "general-purpose"),
            entry(21, 30, "w2", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
            entry(22, 2, "w3", "status", "working"),
            entry(22, 20, "w3", "say", "I will check ABC-123 against the API contract and flag any breaking changes."),
            entry(23, 0, "w4", "status", "working"),
            entry(23, 10, "w4", "action", "Edit"),
            entry(24, 0, "w5", "say", "I will document the new behavior and update the migration notes for ABC-123."),
            entry(25, 0, "w3", "report", "The response format is unchanged."),
            entry(25, 30, "w2", "status", "done"),
            entry(25, 50, "w1", "dismiss", "Explore"),
            entry(25, 55, "w1", "dismiss", "general-purpose"),
            entry(26, 0, "w1", "status", "done"),
            entry(26, 10, "w1", "mode", "tui", reason: "jump"),
            entry(26, 20, "w1", "mode", "headless", reason: "idle"),
            entry(26, 30, "w4", "say", "The regression suite passes. Both the UI fix and the previous patch are covered."),
        ]
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        // The design's ticks: Message, Status and Cast, by their dropdown rows.
        if filtered {
            tick([.message, .status, .cast], in: store)
        }
        return store
    }

    /// The dock under its top bar; `menuOpen` adds the dropdown with its cursor on row `cursor`, and `selected` picks a
    /// worker's tab.
    @MainActor
    private static func workerLogDockView(menuOpen: Bool, workers: Int = 4, cursor: Int = 0, filtered: Bool = true, selected: String? = nil, fullTranscript: Bool = false, familiars: Bool = false, health: Double? = nil, tui: Bool = false, classID: String = "wizard", stage: WorkerLogSpriteStage? = nil) -> DockShellView {
        let store = workerLogStore(workers: workers, filtered: filtered, familiars: familiars, health: health, tui: tui, classID: classID)
        store.selectWorker(selected)
        if fullTranscript {
            store.toggleFullTranscript()
        }
        if menuOpen {
            store.toggleMenu()
            (0..<cursor).forEach { _ in _ = store.handle(.moveDown) }
        }
        let model = DockChromeModel(
            topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true),
            isFullTranscript: { [store] in store.isFullTranscript }
        )
        return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true, stage: stage)), model: model)
    }

    /// The All tab with a familiar of `classID` `ticks` entrance ticks into the entrance it plays on its landed pill: the first three workers
    /// stand, the fourth joins. The stage's clock is held where the entrance is, before the dock first shows, so the render is that frame.
    @MainActor
    private static func workerLogEntranceDockView(classID: String, ticks: Int) -> DockShellView {
        final class Clock { var now: TimeInterval = 1_000 }
        let clock = Clock()
        let stage = WorkerLogSpriteStage(clock: { clock.now })
        let store = workerLogStore(workers: 4, familiars: true, classID: classID)
        stage.observe(master: store.attachedMasterID, workers: Array(store.workerRows.prefix(3)), tabs: Array(store.workers.prefix(3)), selectedID: nil)
        stage.observe(master: store.attachedMasterID, workers: store.workerRows, tabs: store.workers, selectedID: nil)
        clock.now += MotionStep.standard.seconds + Double(ticks) * TrackerAvatarEntrance.playbackTickSeconds
        return workerLogDockView(menuOpen: false, workers: 4, familiars: true, classID: classID, stage: stage)
    }

    /// The lone worker's entrance ticks to render for a class's focus-size art: the start, the tick whose parts reach highest, the middle, the
    /// last, and one past the end, where the familiar rests.
    @MainActor
    private static func loneEntranceTicks(classID: String) -> [(label: String, ticks: Int)] {
        guard let entrance = TrackerAvatarLibrary.workerLogSprites(for: classID, size: .focus)?.animation.entrance else {
            return []
        }
        let reach = (0..<entrance.steps).map { tick in
            entrance.parts.compactMap { $0.steps[tick] }.map { $0.dy + ($0.window?.y0 ?? 0) }.min() ?? 0
        }
        let tallest = reach.indices.min { reach[$0] < reach[$1] } ?? 0
        return [("start", 0), ("tall", tallest), ("mid", entrance.steps / 2), ("end", entrance.steps - 1), ("rest", entrance.steps)]
    }

    /// A master's first worker, `ticks` entrance ticks after it joined: the block opened with its plate and its familiar beside it, as one
    /// worker at the focus size. The stage's clock is held where the entrance is, before the dock first shows, so the render is that frame.
    @MainActor
    private static func workerLogLoneEntranceDockView(classID: String, ticks: Int) -> DockShellView {
        final class Clock { var now: TimeInterval = 1_000 }
        let clock = Clock()
        let stage = WorkerLogSpriteStage(clock: { clock.now })
        let store = workerLogStore(workers: 1, familiars: true, classID: classID)
        stage.observe(master: store.attachedMasterID, workers: [], tabs: [], selectedID: nil)
        stage.observe(master: store.attachedMasterID, workers: store.workerRows, tabs: store.workers, selectedID: nil)
        clock.now += (Double(ticks) + 0.5) * TrackerAvatarEntrance.playbackTickSeconds
        return workerLogDockView(menuOpen: false, workers: 1, familiars: true, classID: classID, stage: stage)
    }

    /// A master whose first read is still on its way, with the filter's chip: nothing is under it yet, and it stays
    /// under the top bar.
    @MainActor
    private static func workerLogPendingView() -> DockShellView {
        let store = WorkerChatStore()
        let sessions = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
            + (1...2).map { TrackerSession(id: "w\($0)", title: "Worker \($0)", repoName: "Repo", agent: "codex", role: "worker", parentID: "m") }
        _ = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        tick([.message, .status], in: store)
        let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
        return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true)), model: model)
    }

    /// Scrolls the first scroll view under `root` to its top, as a user who scrolled all the way up leaves it.
    @MainActor
    private static func scrollFeedToTop(_ root: NSView) {
        guard let scrollView = firstScrollView(in: root) else {
            return
        }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @MainActor
    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        return view.subviews.lazy.compactMap { firstScrollView(in: $0) }.first
    }

    /// A filter that hides every line of a feed that has some: Cast on the tab of the one worker that never ran a tool.
    /// The chip stays over the empty icon, so its x can clear it, and the tabs stay under it.
    @MainActor
    private static func workerLogNothingMatchesView() -> DockShellView {
        let store = workerLogStore(workers: 5)
        store.clearActions()
        store.toggleAction(at: 0)
        store.selectWorker("w5")
        let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
        return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true)), model: model)
    }

    /// A worker row as the tag draws it: working for 12m56s on a model and effort the harness reported, the familiar of a
    /// wizard's company on its disc. `elapsedSince` is the instant the turn began.
    private static func workerTagRow(
        title: String = "Implement ABC-123",
        state: String = "working",
        lifecycle: String = "active",
        model: String = "claude-haiku-5-5",
        effort: String = "max",
        requestedModel: String = "",
        requestedEffort: String = "",
        sessionClass: String = "wizard",
        mode: String = "tui",
        healthScore: Double? = nil,
        compacting: Bool = false
    ) -> TrackerSession {
        TrackerSession(
            id: "w1", title: title, repoName: "Repo", sessionClass: sessionClass, agent: "claude", role: "worker", state: state,
            lifecycle: lifecycle, parentID: "m", elapsedSince: Date().addingTimeInterval(-775), elapsedSeedMS: 775_000,
            compacting: compacting ? TrackerCompacting(since: Date().addingTimeInterval(-20), trigger: "auto") : nil,
            healthScore: healthScore, mode: mode, model: model, reasoningEffort: effort, requestedModel: requestedModel,
            requestedReasoningEffort: requestedEffort
        )
    }

    /// The worker item as the Worker Log draws it: `model · effort` on the narration strip.
    @MainActor
    private static func workerItem(_ row: TrackerSession, title: String) -> some View {
        WorkerItemView(worker: row, title: title, strip: WorkerTag(worker: row, title: title).runtime.joined(separator: " \u{00B7} "))
    }

    /// The tag alone on the dock's fill, 4 clear of the plate at each side and 2 above it, as the PNG is.
    @MainActor
    private static func workerTagDesignView(mode: String = "tui") -> some View {
        let row = workerTagRow(title: "worker-title", mode: mode)
        return workerItem(row, title: row.title)
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(AppPalette.panel.swiftUI)
    }

    /// One tag per state it can hold: working with a time, idle with none, a worker that reported nothing and shows the
    /// request, one with neither, a stopped one, and a title too long for its line.
    @MainActor
    private static func workerTagStatesView() -> some View {
        let rows = [
            workerTagRow(),
            workerTagRow(title: "Idle, no time", state: "idle"),
            workerTagRow(title: "Asked for a model", model: "", effort: "", requestedModel: "claude-haiku-5-5", requestedEffort: "high"),
            workerTagRow(title: "Nothing known, no class", model: "", effort: "", sessionClass: ""),
            workerTagRow(title: "Stopped", state: "stopped", lifecycle: "stopped"),
            workerTagRow(title: "Headless, no badge", mode: "headless"),
            workerTagRow(title: "A model name too long to share its line with the badge", model: "claude-haiku-5-5-with-a-very-long-suffix", effort: "max"),
        ]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                workerItem(row, title: row.title)
            }
            workerItem(workerTagRow(), title: "A worker title that is far too long for its line to hold")
        }
        .padding(Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// A compaction on the worker item: "compacting" where the turn's time stands, beside the TUI badge, on a working worker, an idle one (a manual
    /// compaction), a headless one and one that is not compacting.
    @MainActor
    private static func workerTagCompactingView() -> some View {
        let rows = [
            workerTagRow(title: "Compacting while working", compacting: true),
            workerTagRow(title: "Compacting while idle", state: "idle", compacting: true),
            workerTagRow(title: "Compacting, headless", state: "idle", mode: "headless", compacting: true),
            workerTagRow(title: "Compacting, done", state: "done", mode: "headless", compacting: true),
            workerTagRow(title: "Working, not compacting"),
            workerTagRow(title: "Idle, not compacting", state: "idle"),
        ]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                workerItem(row, title: row.title)
            }
        }
        .padding(Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// The Worker Log as `Worker Chat (Worker Focus).png` draws it: the Action chip on Message, Status and Cast, then
    /// the tag of the selected worker's tab, its lines under it and the tabs at the bottom.
    @MainActor
    private static func workerLogFocusView(compacting: Bool = false) -> DockShellView {
        let store = WorkerChatStore()
        let titles = ["Implement ABC-123", "Fix UI Bug", "Review API", "Add Tests", "Update Docs"]
        let tracker = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
            + titles.enumerated().map { index, title in
                index == 0
                    ? workerTagRow(title: title, state: compacting ? "idle" : "working", compacting: compacting)
                    : TrackerSession(id: "w\(index + 1)", title: title, repoName: "Repo", sessionClass: "wizard", agent: "claude", role: "worker", parentID: "m")
            }
        if let request = store.sync(selectedSessionID: "m", sessions: tracker, isVisible: true) {
            let entries = [
                entry(20, 0, "w1", "status", "working"),
                entry(20, 5, "w1", "say", "Understood. I will start by looking at the ticket and the related files."),
                entry(20, 28, "w1", "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
                entry(20, 40, "w1", "report", "Found a contradiction in the referenced files. Waiting for the master to confirm."),
                entry(20, 52, "w1", "say", "Sent a message to the master. Awaiting response."),
                entry(20, 59, "w1", "status", "done"),
            ] + (compacting ? [
                entry(21, 5, "w1", "compact", "compacting", reason: "auto"),
                WorkerFeedEntry(timestamp: "2026-10-07T08:21:46Z", workerID: "w1", kind: "compact", text: "compacted", reason: "auto", durationMS: 41_000),
                entry(22, 10, "w1", "compact", "compacting", reason: "manual"),
                WorkerFeedEntry(timestamp: "2026-10-07T08:22:13Z", workerID: "w1", kind: "compact", text: "failed", reason: "manual", durationMS: 3_000),
                entry(23, 0, "w1", "compact", "compacting", reason: "auto"),
                entry(23, 30, "w1", "compact", "ended", reason: "auto"),
                entry(24, 0, "w1", "compact", "compacting", reason: "manual"),
            ] : [])
            _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        }
        // The design's ticks: Message, Status and Cast, by their dropdown rows.
        tick([.message, .status, .cast], in: store)
        store.selectWorker("w1")
        let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
        return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true)), model: model)
    }

    /// The Worker Log as the v3 design draws it: five workers of a Sorcerer's company on three agents (two Claude, two Codex, one Pi), the first
    /// on Claude Sonnet at xhigh with a health score, their lines under the Action chip, and either the All tab or the first worker's.
    @MainActor
    private static func workerLogV3View(selectsWorker: Bool) -> DockShellView {
        let store = WorkerChatStore()
        let named = [("Implement ABC-123", "codex"), ("Fix UI Bug", "claude"), ("Review API", "codex"), ("Add Tests", "claude"), ("Update Docs", "pi")]
        let ids = (1...named.count).map { "qm-12345678\(90 + $0)" }
        let tracker = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
            + named.enumerated().map { index, worker in
                TrackerSession(
                    id: ids[index], title: worker.0, repoName: "Repo", sessionClass: "sorcerer", agent: worker.1, role: "worker",
                    state: index == 0 ? "working" : "idle", parentID: "m", elapsedSince: Date().addingTimeInterval(-80),
                    healthScore: index == 0 ? 0.55 : nil, mode: "headless", model: index == 0 ? "claude-sonnet-5-5" : "", reasoningEffort: index == 0 ? "xhigh" : ""
                )
            }
        if let request = store.sync(selectedSessionID: "m", sessions: tracker, isVisible: true) {
            let entries = [
                entry(20, 0, ids[0], "status", "working"),
                entry(20, 5, ids[0], "say", "Understood. I will start by looking at the ticket and the related files."),
                entry(20, 10, ids[1], "say", "Hmm, it seems the changes would revert the previous fix from yesterday. I will confirm with the master."),
                entry(20, 20, ids[0], "message", "Found a contradiction in the referenced files, I should confirm this with the master."),
                entry(20, 30, ids[2], "say", "I will check ABC-123 against the API contract and flag any breaking changes."),
                entry(20, 40, ids[4], "say", "I will document the new behavior and update the migration notes for ABC-123."),
                entry(20, 45, ids[0], "report", "Found a contradiction in the referenced files."),
                entry(20, 52, ids[3], "status", "working"),
                entry(20, 55, ids[0], "say", "Sent a message to the master. Awaiting response."),
                entry(20, 59, ids[0], "status", "done"),
                entry(21, 5, ids[1], "action", "Bash"),
                entry(21, 9, ids[1], "action", "Read"),
                entry(21, 30, ids[4], "status", "done"),
            ]
            _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
        }
        tick([.message, .status, .cast], in: store)
        if selectsWorker {
            store.selectWorker(ids[0])
        }
        let model = DockChromeModel(topBar: .make(mode: .workerChat, artifactRoute: .list, artifactTitle: nil, logAttached: true))
        return DockShellView(body: NSHostingView(rootView: WorkerChatDockView(store: store, areaFocused: true)), model: model)
    }

    /// The dropdown of `Chat Filter.svg` without its worker section: the keyboard cursor on the first row, every Action
    /// box checked but Cast and Thinking (the design predates Thinking, which sits last).
    @MainActor
    private static func workerLogPanelDesignView(hovering: Int? = nil) -> some View {
        var filter = WorkerLogFilter()
        [WorkerLogAction.status, .message].forEach { filter.toggle($0) }
        return WorkerLogFilterPanel(filter: filter, cursor: 0, previewHoveredRow: hovering, onToggle: { _ in })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppPalette.window.swiftUI)
    }

    /// The Action chip of `Selected Filter Item.svg` at its coordinates, with one action ticked and with four, worded as Core
    /// words them.
    @MainActor
    private static func workerLogChipsDesignView() -> some View {
        var one = WorkerLogFilter()
        one.toggle(.status)
        var four = WorkerLogFilter()
        [WorkerLogAction.cast, .status, .thinking, .message].forEach { four.toggle($0) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach([one, four].compactMap(\.actionSummary), id: \.self) { summary in
                WorkerLogChipRow(summary: summary, onClear: {})
            }
        }
        // Each row pads 20 in and 5 down; the design's chips sit 11 in and start 11 down.
        .offset(x: 11 - WorkerChatMetrics.inset, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// One wizard's familiar entering on its pill, at `ticks` playback ticks from the pill landing, left to right: the same figure and pill in each.
    @MainActor
    private static func workerLogEntranceView() -> some View {
        let familiar = WorkerLogSpriteStage.Familiar(id: "w1", classID: "wizard", pose: .idle, beat: 0, finish: nil, enter: nil)
        let tick = TrackerAvatarEntrance.playbackTickSeconds
        let ticks = [0, 2, 4, 6, 8, 10, 14]
        return HStack(alignment: .bottom, spacing: Space.item) {
            ForEach(ticks, id: \.self) { count in
                VStack(spacing: WorkerLogTabMetrics.bandGap) {
                    ZStack(alignment: .bottom) {
                        WorkerLogFamiliarView(familiar: familiar, size: .tab, displayScale: 2, entrance: Double(count) * tick)
                    }
                    .frame(width: 80, height: 100, alignment: .bottom)
                    PillTab(title: "tick \(count)", icon: nil, look: .tab(selected: false, areaFocused: true), selected: false, help: "", accessibilityLabel: "", width: 80)
                }
            }
        }
        .padding(Space.item)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background(AppPalette.panel.swiftUI)
    }

    /// The chat feed's rows (static, so the off-screen renderer sees them all) over the dock's panel fill.
    @MainActor
    private static func workerChatView() -> some View {
        let (store, _) = workerChatStore()
        return VStack(alignment: .leading, spacing: 0) { WorkerChatRows(lines: store.lines) }
            .padding(WorkerChatMetrics.inset)
            .frame(maxHeight: .infinity, alignment: .top)
            .frame(width: DockWidthPreference.panelWidth)
            .background(AppPalette.panel.swiftUI)
    }

    /// The real scrolling feed at the dock's width, for checking the bottom anchor.
    @MainActor
    private static func workerChatFeedView(rounds: Int, entryLimit: Int? = nil) -> some View {
        let (store, _) = workerChatStore(rounds: rounds, entryLimit: entryLimit)
        return WorkerChatFeedView(lines: store.lines, revision: store.revision, trimCount: store.trimCount, appended: store.lastUpdateAppended)
            .frame(width: DockWidthPreference.panelWidth)
            .background(AppPalette.panel.swiftUI)
    }

    /// One item in the frame of `Chat Item.svg`: time, logo, bold name, text. No padding, so the
    /// geometry lands on the SVG's own coordinates.
    @MainActor
    private static func chatItemDesignView() -> some View {
        WorkerChatRows(lines: [
            WorkerChatLine(id: "design", time: "08:20", agent: "codex", segments: [
                WorkerChatSegment("Worker name:", .name),
                WorkerChatSegment(" Finished the task given and reported to the master.", .normal),
            ]),
        ])
        .frame(width: 480, height: 32, alignment: .topLeading)
    }

    /// The five text variants of `Chat Item Text.svg`. The artboard has no time column, so the item's left
    /// edge (where the time would start) sits at its 1pt border: the name lands at x 62 and wrapped lines
    /// start at x 11, under the time. The plain item still wraps after "and": its first line is as wide as before.
    @MainActor
    private static func chatItemTextDesignView() -> some View {
        let plain = [WorkerChatSegment("Worker name:", .name), WorkerChatSegment(" Finished the task given and reported to the master.", .normal)]
        return WorkerChatRows(lines: [
            WorkerChatLine(id: "plain", time: "", agent: "", segments: plain),
            WorkerChatLine(id: "status", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [Awoken]", .working),
            ]),
            WorkerChatLine(id: "cast", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [Bash](x2) [Edit](x4)", .rarity(.common)),
                WorkerChatSegment(" swift test", .normal),
            ]),
            WorkerChatLine(id: "used", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [\(WorkerChatLineBuilder.reportItem)]", .rarity(.rare)),
                WorkerChatSegment(" The fix is in.", .normal),
            ]),
            WorkerChatLine(id: "received", time: "", agent: "", segments: [
                WorkerChatSegment("Worker Name:", .name),
                WorkerChatSegment(" [\(WorkerChatLineBuilder.ordersItem)]", .rarity(.epic)),
                WorkerChatSegment(" Fix the failing test.", .normal),
            ]),
        ])
        .padding(WorkerChatMetrics.inset)
        .frame(width: 441, alignment: .leading)
        .offset(x: 1 - WorkerChatMetrics.inset, y: 1)
        .frame(width: 441, height: 174, alignment: .topLeading)
    }

    /// One item with its time, three lines long at the worker chat dock's width: wrapped lines should run under the time.
    @MainActor
    private static func chatItemWrappedView() -> some View {
        WorkerChatRows(lines: [
            WorkerChatLine(id: "wrapped", time: "08:20", agent: "codex", segments: [
                WorkerChatSegment("Worker name:", .name),
                WorkerChatSegment(" Finished the task given and reported to the master, then waited for the review while the tests ran again on the branch and the merge completed.", .normal),
            ]),
        ])
        .padding(WorkerChatMetrics.inset)
        .frame(width: DockWidthPreference.panelWidth, alignment: .leading)
        .background(AppPalette.panel.swiftUI)
    }

    /// A list with a master, a shell row, and two masters with their workers' circles.
    @MainActor
    private static func breathingListView() -> some View {
        func session(_ id: String, title: String, repo: String, color: String, agent: String = "codex", role: String = "master", state: String = "working", snippet: String, parentID: String = "", workers: Int = 0) -> TrackerSession {
            TrackerSession(id: id, title: title, repoName: repo, displayColor: color, agent: agent, role: role, state: state, snippet: snippet, parentID: parentID, workerCount: workers, elapsedSeedMS: 5_420_000)
        }
        let cursor = session("c", title: "Refine shell aliases for faster navigation", repo: "Dotfiles", color: "lime", snippet: "Implement request routing and recovery")
        let shell = TrackerSession(id: "s", title: "Local shell", repoName: "Dotfiles", displayColor: "lime", agent: "shell", role: "shell", state: "active", snippet: "")
        let master = session("m", title: "Design quest progression data model", repo: "Questmaster", color: "yellow", role: "master", snippet: "Update onboarding docs and reference", workers: 2)
        let workerA = session("m1", title: "Add worker grouping to renderer", repo: "Questmaster", color: "yellow", role: "worker", snippet: "Bash: rg -n sampleQuery src/", parentID: "m")
        let workerB = session("m2", title: "Review worker circle badges", repo: "Questmaster", color: "yellow", agent: "claude", role: "worker", state: "blocked", snippet: "Waiting for permission to edit files", parentID: "m")
        let circled = session("k", title: "Trace parser slowdown in large logs", repo: "Scry", color: "magenta", agent: "claude", role: "master", snippet: "Profiled tokenization on long captures", workers: 3)
        let kids = [
            session("k1", title: "One", repo: "Scry", color: "magenta", role: "worker", snippet: "a", parentID: "k"),
            session("k2", title: "Two", repo: "Scry", color: "magenta", role: "worker", snippet: "a", parentID: "k"),
            session("k3", title: "Three", repo: "Scry", color: "magenta", agent: "claude", role: "worker", state: "idle", snippet: "a", parentID: "k"),
        ]
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: [cursor, shell]),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: [master, workerA, workerB]),
            TrackerRepo(id: "scry", name: "Scry", color: "magenta", sessions: [circled] + kids),
        ])))
        return TrackerRootView(
            store: store,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The terminal pane after its session ended: the real shell view with its ended icon up over the terminal's fill.
    @MainActor
    private static func terminalEndedView() -> NSView {
        let body = NSView()
        body.wantsLayer = true
        body.layer?.backgroundColor = AppPalette.terminal.cgColor
        let shell = TerminalShellView(body: body)
        shell.showEnded()
        return shell
    }

    /// The tracker with no sessions and a connected backend: the empty state alone.
    @MainActor
    private static func trackerEmptyView() -> some View {
        TrackerRootView(
            store: RuntimeStore(sourceLabel: "preview"),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// `TrackerHeader` on the window colour, `Space.section` from the canvas's top left.
    @MainActor
    private static func trackerHeaderView() -> some View {
        TrackerHeader()
            .padding(Space.section)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func skeletonView() -> some View {
        let store = RuntimeStore(sourceLabel: "preview")
        store.apply(RuntimeUpdate(connection: .connecting))
        return TrackerRootView(
            store: store,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func trackerView(connection: ConnectionState = .connected) -> some View {
        let store = trackerPreviewStore()
        store.apply(RuntimeUpdate(connection: connection))
        return TrackerRootView(
            store: store,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The tracker with the sessions `Property 1=Tracker (Simplified).svg` lays out: seven masters in three projects,
    /// two workers' circles under the second, nine workers under the fourth and three under the sixth. Its strings
    /// are the SVG's. Every session idles unless `states` gives its id one, and `selectedID` is the keyboard cursor.
    @MainActor
    private static func trackerListDesignView(states: [String: String] = [:], selectedID: String? = nil) -> some View {
        func session(_ id: String, repo: String, color: String, agent: String, role: String, parent: String = "") -> TrackerSession {
            TrackerSession(
                id: id,
                title: role == "worker" ? "worker-title" : "Session Title",
                repoName: repo,
                displayColor: color,
                agent: agent,
                role: role,
                state: states[id] ?? "idle",
                snippet: role == "worker" ? "Ranked exact matches a..." : "Ranked exact matches and row...",
                parentID: parent
            )
        }
        func workers(_ parent: String, repo: String, color: String, _ agents: [String]) -> [TrackerSession] {
            agents.enumerated().map { session("\(parent)-w\($0.offset)", repo: repo, color: color, agent: $0.element, role: "worker", parent: parent) }
        }
        let dotfiles = [
            session("m1", repo: "Dotfiles", color: "lime", agent: "codex", role: "master"),
            session("m2", repo: "Dotfiles", color: "lime", agent: "codex", role: "master"),
        ] + workers("m2", repo: "Dotfiles", color: "lime", ["codex", "codex"])
        let questmaster = [
            session("m3", repo: "Questmaster", color: "yellow", agent: "codex", role: "master"),
            session("m4", repo: "Questmaster", color: "yellow", agent: "codex", role: "master"),
        ] + workers("m4", repo: "Questmaster", color: "yellow", [
            "claude", "codex", "claude", "claude", "codex", "codex", "codex", "codex", "codex",
        ])
        let scry = [
            session("m5", repo: "Scry", color: "blue", agent: "codex", role: "master"),
            session("m6", repo: "Scry", color: "blue", agent: "codex", role: "master"),
            session("m7", repo: "Scry", color: "blue", agent: "codex", role: "master"),
        ] + workers("m6", repo: "Scry", color: "blue", ["codex", "codex", "codex"])
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: selectedID ?? "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: questmaster),
            TrackerRepo(id: "scry", name: "Scry", color: "blue", sessions: scry),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: selectedID == nil ? .terminal : .tracker)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The health pips on the plates: masters at scores 1.0, 0.55 and 0 (the reserve pip alone), 0.9 and one with no score.
    @MainActor
    private static func trackerHealthPipsView() -> some View {
        func session(_ id: String, score: Double?) -> TrackerSession {
            TrackerSession(
                id: id, title: "Session Title", repoName: "Example", displayColor: "lime",
                agent: "claude", role: "master", state: "idle",
                snippet: "Ranked exact matches and row...",
                healthScore: score, healthScoreReason: score == nil ? "" : "context 180K of 250K"
            )
        }
        let sessions = [
            session("h1", score: 1.0), session("h2", score: 0.55), session("h3", score: 0), session("h4", score: nil),
            session("h5", score: 0.9),
        ]
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "example", name: "Example", color: "lime", sessions: sessions)])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// Every gap in a list, all `TrackerListMetrics.spacing`: between plain sessions, after a session's row of worker
    /// circles, between projects, and after a session whose cast row is open. Project one has a plain session, one with
    /// two workers, a plain one casting Bash (its cast row open), a plain one with a row of three, and a plain one; project
    /// two ends on a session with a row of circles; project three has one plain session.
    @MainActor
    private static func trackerListGapsView() -> some View {
        let colors = ["Dotfiles": "lime", "Questmaster": "yellow", "Scry": "blue"]
        func session(_ id: String, _ repo: String, role: String = "master", parent: String = "") -> TrackerSession {
            let casting = id == "a3"
            return TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : "Session Title", repoName: repo, displayColor: colors[repo] ?? "lime",
                agent: "codex", role: role, state: casting ? "working" : "idle",
                snippet: role == "worker" ? "Ranked exact matches a..." : "Ranked exact matches and row...", parentID: parent,
                cast: casting ? TrackerCast(tool: "Bash", startedAt: Date().addingTimeInterval(-2), typicalMS: 6000) : nil
            )
        }
        func workers(_ parent: String, _ repo: String, _ count: Int) -> [TrackerSession] {
            (0..<count).map { session("\(parent)-w\($0)", repo, role: "worker", parent: parent) }
        }
        let dotfiles = [session("a1", "Dotfiles"), session("a2", "Dotfiles")] + workers("a2", "Dotfiles", 2)
            + [session("a3", "Dotfiles"), session("a4", "Dotfiles")] + workers("a4", "Dotfiles", 3) + [session("a5", "Dotfiles")]
        let questmaster = [session("b1", "Questmaster")] + workers("b1", "Questmaster", 2)
        let scry = [session("c1", "Scry")]
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: questmaster),
            TrackerRepo(id: "scry", name: "Scry", color: "blue", sessions: scry),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The list with every status on show: a working master, a selected one that works with two worker circles (one
    /// working), a blocked master, and rows whose circles run through the statuses.
    @MainActor
    private static func trackerListStatusView() -> some View {
        trackerListDesignView(
            states: [
                "m1": "working", "m2": "working", "m2-w0": "working",
                "m4-w0": "working", "m4-w2": "blocked", "m4-w3": "needs-input", "m4-w4": "working", "m4-w5": "error",
                "m5": "blocked",
                "m6-w0": "working", "m6-w2": "error",
                "m7": "error",
            ],
            selectedID: "m2"
        )
    }

    /// The status a nameplate fixture shows: the status flag in its name, or working.
    private static func fixtureState(_ flags: Set<String>) -> String {
        let states = [("error", "error"), ("idle", "idle"), ("blocked", "blocked"), ("done", "done"), ("needs", "needs-input")]
        return states.first(where: { flags.contains($0.0) })?.1 ?? "working"
    }

    /// One row of the Figma "Tracker Item" variants with the same strings, for side-by-side comparison.
    @MainActor
    private static func nameplateFixtureView(role fixture: String) -> some View {
        let fixtureParts = fixture.split(separator: "-").map(String.init)
        let role = fixtureParts[0]
        // Suffixes: a display color, and the row states "selected" (keyboard cursor, no throwaway
        // cursor row above), "attached" (open in the terminal) and "unfocused" (focus is elsewhere).
        let flags = Set(fixtureParts.dropFirst())
        // The "design" flag swaps in the strings and the indigo the plate SVGs show, for side-by-side comparison with them.
        let isDesign = flags.contains("design")
        let displayColor = ["yellow", "magenta"].first(where: flags.contains) ?? (isDesign ? "indigo" : "lime")
        let highlightsFixtureRow = flags.contains("selected") || flags.contains("attached")
        let title = isDesign ? "Session Title" : "Skills Improvements and stuff that ge..."
        let repoName = isDesign ? "Project" : "Title"
        let defaultElapsed = isDesign ? 80_000 : 5_420_000
        // The "compacting" flag puts the master and every second circle (the first, the third) in a compaction.
        let compactingIDs: Set<String> = flags.contains("compacting") ? ["a", "w0", "w2"] : []
        func session(_ id: String, role: String, agent: String = "codex", state: String = fixtureState(flags), lifecycle: String = "active", snippet: String, parentID: String = "", elapsed: Int? = nil) -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : title, repoName: repoName, displayColor: displayColor, agent: agent, role: role, state: state,
                lifecycle: lifecycle, snippet: snippet, parentID: parentID, elapsedSeedMS: elapsed ?? defaultElapsed,
                compacting: compactingIDs.contains(id) ? TrackerCompacting(since: Date().addingTimeInterval(-20), trigger: "auto") : nil
            )
        }
        let snippet = isDesign ? "Ranked exact matches and row..." : "Bash: sed -n ‘241, 460p’ /Users/johndoe/..."
        var sessions: [TrackerSession]
        switch role {
        case "shell":
            sessions = [session("a", role: "shell", agent: "shell", snippet: snippet)]
        case "master":
            sessions = [session("a", role: "master", snippet: snippet)]
        case "stopped":
            sessions = [session("a", role: "master", state: "stopped", lifecycle: "stopped", snippet: snippet)]
        default:
            sessions = [session("a", role: "master", snippet: snippet)]
            let twoGroups = [("codex", "working"), ("codex", "working"), ("claude", "idle"), ("claude", "idle")]
            let sixGroups = twoGroups + [("codex", "idle"), ("codex", "idle"), ("claude", "working"), ("pi", "blocked"), ("pi", "blocked"), ("claude", "idle"), ("claude", "needs-input"), ("codex", "error")]
            // The master SVG's own row: seven codex circles and "+2".
            let designRow = Array(repeating: ("codex", "idle"), count: 9)
            let pills = role.hasPrefix("overflow") ? (isDesign ? designRow : sixGroups) : twoGroups
            for (index, pill) in pills.enumerated() {
                sessions.append(session("w\(index)", role: "worker", agent: pill.0, state: pill.1, snippet: snippet, parentID: "a"))
            }
        }
        let highlightedID = sessions.first?.id ?? ""
        let store = RuntimeStore(
            sourceLabel: "preview",
            currentTerminalSessionID: flags.contains("attached") || flags.contains("selected") ? highlightedID : "none"
        )
        // The first row is the keyboard cursor, so park a throwaway row above the fixture.
        let cursorRow = TrackerSession(id: "cursor", title: "Cursor", repoName: "Cursor", displayColor: "blue", agent: "shell", role: "shell", state: "active", snippet: "")
        var repos = [TrackerRepo(id: "title", name: repoName, color: displayColor, sessions: sessions)]
        if !highlightsFixtureRow {
            repos.insert(TrackerRepo(id: "cursor", name: "Cursor", color: "blue", sessions: [cursorRow]), at: 0)
        }
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: repos)))
        let focusedRegion: FocusRegion = flags.contains("unfocused") ? .terminal : .tracker
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: focusedRegion)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// One master plate per state, 80 points apart from y 20: idle, the cursor (the tracker focused, or the plate under the
    /// pointer), the cursor in an unfocused tracker away from the pointer (no band), the cursor on a working plate,
    /// working, being recoloured, recoloured under the cursor, blocked. The plates are drawn directly, with their logos.
    @MainActor
    private static func plateBandsView() -> some View {
        func status(_ state: String) -> NSColor {
            TrackerRenderer.status(for: TrackerSession(id: "s", title: "", repoName: "", agent: "codex", role: "master", state: state)).color
        }
        let states: [(highlighted: Bool, focused: Bool, recoloring: Bool, status: NSColor?)] = [
            (false, true, false, nil), (true, true, false, nil), (true, false, false, nil),
            (true, true, false, status("working")), (false, true, false, status("working")),
            (false, true, true, nil), (true, true, true, nil),
            (false, true, false, status("blocked")),
        ]
        let rowYs = states.indices.map { 20 + CGFloat($0) * 80 }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(states.enumerated()), id: \.offset) { index, state in
                ZStack(alignment: .topLeading) {
                    TrackerNameplateBackground(
                        artwork: TrackerMasterPlate.artwork,
                        rowHeight: TrackerMasterPlate.canvasSize.height,
                        color: AppPalette.displayColor("lime") ?? AppPalette.accent,
                        showsCursor: PlateBand.showsCursor(highlighted: state.highlighted, areaFocused: state.focused),
                        isRecoloring: state.recoloring,
                        statusColor: state.status,
                        ring: state.status == nil ? .none : (state.status == status("blocked") ? .steady : .spinning),
                        text: EmptyView()
                    )
                    TrackerAgentMark(agent: "codex", shortcutNumber: nil, diameter: TrackerMasterPlate.portraitDiameter, logoSide: TrackerMasterPlate.logoSide)
                        .offset(x: TrackerMasterPlate.portraitOrigin.x, y: TrackerMasterPlate.portraitOrigin.y)
                }
                .offset(x: 20, y: rowYs[index])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// The pointer's hover look beside the keys' looks: a dropdown (shared chrome) with a resting row, the row under
    /// the pointer and the keyboard row; Quest Log rows at rest, under the pointer and selected. Drawn from the looks,
    /// as `stateRow` does.
    @MainActor
    private static func hoverLooksView() -> some View {
        func row(_ title: String, _ look: RowLook, radius: CGFloat) -> some View {
            BaselineText(title, font: look.bold ? AppFonts.questLogRowSelected : AppFonts.questLogBody, color: look.text.color, baseline: 20)
                .padding(.horizontal, 10)
                .frame(width: 180, height: 30, alignment: .topLeading)
                .background {
                    if let fill = look.fill {
                        RoundedRectangle(cornerRadius: radius).fill(fill.color.swiftUI)
                    }
                    if let outline = look.outline {
                        RoundedRectangle(cornerRadius: radius).strokeBorder(outline.color.swiftUI, lineWidth: Token.Size.divider)
                    }
                }
        }
        return HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 0) {
                row("@project: rest", .rest, radius: 0)
                row("@project: pointer", RowLook.rest.underPointer(true), radius: 0)
                row("@project: keys", .highlighted, radius: 0)
                row("@project: rest", .rest, radius: 0)
            }
            .padding(Token.Size.divider)
            .background(AppPalette.window.swiftUI)
            .clipShape(RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius).strokeBorder(AppPalette.controlBorder.swiftUI, lineWidth: Token.Size.divider))
            VStack(spacing: 5) {
                row("Quest rest", .rest, radius: 3)
                row("Quest pointer", RowLook.rest.underPointer(true), radius: 3)
                row("Quest selected", .selected, radius: 3)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// The cursor's plate three ways, 80 apart: the tracker focused; the tracker unfocused (no band); the tracker
    /// unfocused with the pointer on the plate (the hover band, one step below the cursor's).
    @MainActor
    private static func trackerCursorView() -> some View {
        let cases = [(focused: true, pointerOver: false), (focused: false, pointerOver: false), (focused: false, pointerOver: true)]
        return ZStack(alignment: .topLeading) {
            ForEach(Array(cases.enumerated()), id: \.offset) { index, state in
                let showsCursor = PlateBand.showsCursor(highlighted: true, areaFocused: state.focused)
                ZStack(alignment: .topLeading) {
                    TrackerNameplateBackground(
                        artwork: TrackerMasterPlate.artwork,
                        rowHeight: TrackerMasterPlate.canvasSize.height,
                        color: AppPalette.displayColor("lime") ?? AppPalette.accent,
                        showsCursor: showsCursor,
                        pointerOver: state.pointerOver,
                        isRecoloring: false,
                        statusColor: nil,
                        ring: .none,
                        text: EmptyView()
                    )
                    TrackerAgentMark(agent: "codex", shortcutNumber: nil, diameter: TrackerMasterPlate.portraitDiameter, logoSide: TrackerMasterPlate.logoSide)
                        .offset(x: TrackerMasterPlate.portraitOrigin.x, y: TrackerMasterPlate.portraitOrigin.y)
                }
                .offset(x: 20, y: 20 + CGFloat(index) * 80)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// Each elemental's five poses in the worker slot. Named by RENDER_ONLY=elemental-effects.
    @MainActor
    private static func elementalEffectsView() -> some View {
        let familiars = TrackerAvatarSprites.bundledFamiliars()
        let rows = ["sorcerer", "wizard"]
        return VStack(alignment: .leading, spacing: Space.item) {
            ForEach(rows, id: \.self) { classID in
                HStack(spacing: 0) {
                    Text(classID).font(Font(AppFonts.monoSmall)).foregroundStyle(AppPalette.text.swiftUI)
                        .frame(width: 90, alignment: .leading)
                    ForEach(TrackerAvatarPose.familiarPoses, id: \.self) { pose in
                        TrackerAvatarSlot(pose: pose, sprites: familiars[classID])
                            .frame(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
                    }
                }
            }
        }
        .background(AppPalette.window.swiftUI)
    }

    @MainActor
    /// Each familiar's five poses in the tracker's own slot, one row per class, each on its first frame: idle, thinking, working, calling
    /// out and the bow. Off-screen, so the sole sits where the tracker puts it. Named by RENDER_ONLY=familiar-slots.
    private static func familiarSlotsView() -> some View {
        let familiars = TrackerAvatarSprites.bundledFamiliars()
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(familiars.keys.sorted(), id: \.self) { classID in
                HStack(spacing: 0) {
                    Text(classID).font(Font(AppFonts.monoSmall)).frame(width: 90, alignment: .leading)
                    ForEach(TrackerAvatarPose.familiarPoses, id: \.self) { pose in
                        TrackerAvatarSlot(pose: pose, sprites: familiars[classID])
                            .frame(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
                    }
                }
            }
        }
        .background(AppPalette.window.swiftUI)
    }

    /// A master's portrait with the Command-held shortcut number on, on a whole-point origin, to measure the number's
    /// centring on the disc.
    @MainActor
    private static func portraitNumbersView() -> some View {
        ZStack(alignment: .topLeading) {
            TrackerAgentMark(agent: "codex", shortcutNumber: 3, diameter: TrackerMasterPlate.portraitDiameter, logoSide: TrackerMasterPlate.logoSide)
                .offset(x: 5, y: 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// Casts as the Figma mocks show them, through the real tracker: "master" is a master casting Bash 2.5s into its
    /// learned 6s with four workers; "list" adds a master with a worker casting Edit and a third master; "shimmer" is a master running an MCP tool with no learned duration. Narration fills the colour bars.
    @MainActor
    private static func castFixtureView(_ fixture: String) -> some View {
        let now = Date()
        func session(_ id: String, role: String, title: String, parent: String = "", cast: TrackerCast? = nil, narration: String = "") -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoName: "questmaster", displayColor: "indigo", agent: "codex", role: role,
                state: "working", snippet: "Bash: npm test", parentID: parent, elapsedSeedMS: 80_000,
                narration: narration, cast: cast
            )
        }
        let bash = TrackerCast(tool: "Bash", startedAt: now.addingTimeInterval(-2.5), typicalMS: 6000)
        let mcp = TrackerCast(tool: "mcp__linear__save_issue", startedAt: now.addingTimeInterval(-1), typicalMS: 0)
        let edit = TrackerCast(tool: "Edit", startedAt: now.addingTimeInterval(-0.3), typicalMS: 1000)
        let master = session(
            "qm-1", role: "master", title: "Review PRs", cast: fixture == "shimmer" ? mcp : bash,
            narration: "It seems that something is still failing in the login flow."
        )
        let workers = (0..<4).map { session("qm-1-w\($0)", role: "worker", title: "worker-title", parent: "qm-1") }
        var sessions = [master] + workers
        if fixture == "list" {
            sessions += [
                session("qm-2", role: "master", title: "Plan release", narration: "Drafting the changelog from the merged PRs."),
                session("qm-2-w", role: "worker", title: "worker-title", parent: "qm-2", cast: edit, narration: "Ranked exact matches and rows by recency."),
                session("qm-3", role: "master", title: "Fix login", narration: "Waiting for review on #312."),
            ]
        }
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "questmaster", name: "questmaster", color: "indigo", sessions: sessions),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// A master with eight workers and a master with one, with class portraits carrying the agent's badge at the corner.
    @MainActor
    private static func classPlatesView() -> some View {
        func session(_ id: String, role: String, title: String, sessionClass: String, parent: String = "", state: String = "working") -> TrackerSession {
            TrackerSession(
                id: id, title: title, repoName: "project", displayColor: "indigo", sessionClass: sessionClass, agent: "codex", role: role,
                state: state, snippet: "Ranked exact matches and row...", parentID: parent, elapsedSeedMS: 80_000,
                cast: id == "a" ? TrackerCast(tool: "Bash", startedAt: Date().addingTimeInterval(-2.5), typicalMS: 6000) : nil
            )
        }
        let workers = (0..<8).map { session("a-w\($0)", role: "worker", title: "worker-title", sessionClass: "paladin", parent: "a", state: "idle") }
        let sessions = [session("a", role: "master", title: "Session Title", sessionClass: "paladin")] + workers + [
            session("b", role: "master", title: "Session Title", sessionClass: "wizard", state: "idle"),
            session("b-w", role: "worker", title: "worker-title", sessionClass: "wizard", parent: "b"),
        ]
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "project", name: "project", color: "indigo", sessions: sessions)])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// Every bundled class as a master plate with four worker circles, beside a pair of selected-session panels. The
    /// master artwork, worker circles, badge marks, and panels are production views.
    @MainActor
    private static func trackerAllClassPlatesView() -> some View {
        let classes: [SessionClass] = [.cleric, .rogue, .paladin, .wizard, .barbarian, .druid, .bard]
        let sessions = classes.flatMap { sessionClass -> [TrackerSession] in
            let masterID = "class-\(sessionClass.rawValue)"
            let master = TrackerSession(
                id: masterID,
                title: "\(sessionClass.displayName) session",
                repoName: "Questmaster",
                displayColor: "indigo",
                sessionClass: sessionClass.rawValue,
                agent: "codex",
                role: "master",
                state: "idle",
                snippet: "Checking portrait details"
            )
            let workers = (0..<4).map { index in
                TrackerSession(
                    id: "\(masterID)-w\(index)",
                    title: "Worker \(index)",
                    repoName: "Questmaster",
                    displayColor: "indigo",
                    sessionClass: sessionClass.rawValue,
                    agent: "claude",
                    role: "worker",
                    state: "idle",
                    snippet: "Reviewing the class art",
                    parentID: masterID
                )
            }
            return [master] + workers
        }
        var snapshot = RuntimeSnapshot.empty(sourceLabel: "preview")
        snapshot.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "indigo", sessions: sessions),
        ])))
        let groups = TrackerRenderer.tracker(snapshot).repos.flatMap(\.groups)

        return HStack(alignment: .top, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.group) {
                Text("Tracker plates")
                    .font(AppFonts.trackerTitle.swiftUI)
                    .foregroundStyle(AppPalette.accent.swiftUI)
                VStack(alignment: .leading, spacing: Space.section) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: Space.row) {
                            Text(SessionClass(id: group.root.session.sessionClass)?.displayName ?? "Class")
                                .font(AppFonts.monoSmall.swiftUI)
                                .foregroundStyle(AppPalette.textMeta.swiftUI)
                            classPlateFixtureRow(group.root, workers: group.workers)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: Space.group) {
                Text("Selected session panel")
                    .font(AppFonts.trackerTitle.swiftUI)
                    .foregroundStyle(AppPalette.accent.swiftUI)
                selectedSessionPortraitPanel(
                    .master(.cleric),
                    title: "Cleric session",
                    id: "qm-cleric"
                )
                selectedSessionPortraitPanel(
                    .familiar(.wizard),
                    title: "Wizard familiar",
                    id: "qm-wizard-worker"
                )
            }
            .frame(width: SelectedSessionPanel.canvasSize.width, alignment: .leading)
        }
        .padding(Space.section)
        .frame(width: 580, height: 1240, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// One production master plate with its portrait badge and the real worker-circle row.
    @MainActor
    private static func classPlateFixtureRow(_ rendered: TrackerRenderedSession, workers: [TrackerRenderedSession]) -> some View {
        typealias Plate = TrackerMasterPlate
        let session = rendered.session
        let portrait = SessionPortrait(session: session)
        let hasWorkers = !workers.isEmpty
        return ZStack(alignment: .topLeading) {
            TrackerNameplateBackground(
                artwork: Plate.artwork,
                rowHeight: Plate.canvasSize.height,
                color: rendered.groupColor,
                showsCursor: false,
                isRecoloring: false,
                statusColor: nil,
                ring: .none,
                portrait: portrait,
                text: EmptyView()
            )
            classPlateFixtureText(rendered)
            if portrait != nil {
                classPlateFixtureBadge(agent: session.agent)
                    .offset(x: Plate.badgeOrigin.x, y: Plate.badgeOrigin.y)
            }
            if hasWorkers {
                TrackerWorkerSummaryRow(workers: workers)
                    .offset(x: Plate.circlesX, y: Plate.circlesY)
            }
        }
        .frame(
            width: Plate.canvasSize.width,
            height: Plate.rowHeight(showsCircles: hasWorkers),
            alignment: .topLeading
        )
    }

    @MainActor
    private static func classPlateFixtureText(_ rendered: TrackerRenderedSession) -> some View {
        let session = rendered.session
        let title = session.title.isEmpty ? session.id : session.title
        let snippet = TrackerRenderer.snippet(for: session)
        typealias Plate = TrackerMasterPlate
        return ZStack(alignment: .topLeading) {
            TrackerPlateLine(
                text: "Questmaster",
                font: AppFonts.monoSmall,
                color: TrackerNameplateColor.barLightness(rendered.groupColor),
                x: Plate.textX,
                width: Plate.textRightEdge - Plate.textX,
                baseline: Plate.projectBaseline
            )
            TrackerPlateLine(
                text: title,
                font: AppFonts.trackerTitle,
                color: AppPalette.text,
                x: Plate.textLayout.titleX,
                width: Plate.textLayout.titleWidth(time: ""),
                baseline: Plate.textLayout.titleBaseline,
                castsShadow: true
            )
            if !snippet.isEmpty {
                TrackerPlateLine(
                    text: snippet,
                    font: AppFonts.trackerSummary,
                    color: AppPalette.textMeta,
                    x: Plate.textX,
                    width: Plate.textRightEdge - Plate.textX,
                    baseline: Plate.snippetBaseline,
                    castsShadow: true
                )
            }
        }
    }

    @MainActor
    private static func classPlateFixtureBadge(agent: String) -> some View {
        ZStack {
            Circle().fill(AppPalette.panel.swiftUI)
            Circle().strokeBorder(AppPalette.lineSoftSubtle.swiftUI, lineWidth: Token.Size.divider)
            if let image = TrackerAgentMark.image(
                for: agent,
                side: TrackerPlateDesign.badgeLogoSide,
                tint: AppPalette.agentMarkTint
            ) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: TrackerPlateDesign.badgeLogoSide, height: TrackerPlateDesign.badgeLogoSide)
                    .clipShape(Circle())
            }
        }
        .frame(width: TrackerPlateDesign.badgeDiameter, height: TrackerPlateDesign.badgeDiameter)
    }

    @MainActor
    private static func selectedSessionPortraitPanel(_ portrait: SessionPortrait, title: String, id: String) -> some View {
        SelectedSessionPanel(
            content: SelectedSessionPanelContent(
                title: title,
                id: id,
                projectName: "Questmaster",
                projectColor: NSColor(hex: 0x7A7AF0),
                portrait: portrait
            ),
            onCopyID: { _ in }
        )
        .frame(width: SelectedSessionPanel.canvasSize.width, height: SelectedSessionPanel.canvasSize.height)
    }

    /// The shell row in each state: rest, under the pointer, the keyboard cursor (an outline), the attached shell (filled and
    /// bold) and the cursor on the attached shell (both), then the same in a display colour, which tints the title in every
    /// state. `gapless` stacks a short run of them as the tracker does (no gap), an attached row above a cursor row among
    /// them, to show the outlined row stays apart from the filled one; the sheet itself puts `Space.item` between rows.
    @MainActor
    private static func shellRowStatesView(gapless: Bool = false) -> some View {
        let states: [(name: String, color: String, viewed: Bool, cursor: Bool, hovered: Bool)]
        if gapless {
            states = [
                ("attached", "", true, false, false), ("cursor", "", false, true, false), ("rest", "", false, false, false),
                ("hovered", "", false, false, true), ("rest again", "", false, false, false),
                ("green attached", "green", true, false, false), ("green cursor", "green", false, true, false),
            ]
        } else {
            states = [
                ("rest", "", false, false, false),
                ("hovered", "", false, false, true),
                ("cursor", "", false, true, false),
                ("attached", "", true, false, false),
                ("attached, cursor", "", true, true, false),
                ("green, rest", "green", false, false, false),
                ("green, hovered", "green", false, false, true),
                ("green, cursor", "green", false, true, false),
                ("green, attached", "green", true, false, false),
                ("green, attached, cursor", "green", true, true, false),
            ]
        }
        return VStack(alignment: .leading, spacing: gapless ? 0 : Space.item) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                let session = TrackerSession(id: "qm-\(state.name)", title: "Shell", repoName: "", displayColor: state.color, agent: "")
                TrackerShellRow(
                    rendered: TrackerRenderedSession(session: session, status: TrackerRenderer.status(for: session), groupColor: AppPalette.muted, recolorEditHint: nil),
                    isViewed: state.viewed,
                    isSelected: state.cursor,
                    areaFocused: true,
                    shortcutNumber: nil,
                    commandLongPressIsActive: false,
                    previewHovered: state.hovered,
                    onHighlight: {},
                    onActivate: {},
                    onEdit: {}
                )
            }
        }
        .padding(.leading, Space.section)
        .padding(.top, Space.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// The tracker with masters, workers and the shells under them: one shell attached (filled,
    /// bold), one with a colour, one plain. `extraMasters` lengthens the plates' list until it is cut at the section's
    /// clearance; `extraShells` crowds the section until it stops at its max height and scrolls to `viewedShell`.
    @MainActor
    private static func trackerWithShellsView(extraMasters: Int = 0, extraShells: Int = 0, viewedShell: String = "qm-shell-viewed") -> some View {
        func session(_ id: String, _ repo: String, role: String = "master", sessionClass: String = "", agent: String, parent: String = "", state: String = "idle") -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : "Session Title", repoName: repo, displayColor: "indigo", sessionClass: sessionClass,
                agent: agent, role: role, state: state, snippet: "Ranked exact matches and row...", parentID: parent, elapsedSeedMS: 80_000
            )
        }
        func shell(_ id: String, color: String = "") -> TrackerSession {
            TrackerSession(id: id, title: "Shell", repoName: "", displayColor: color, agent: "shell", role: "shell", state: "idle", snippet: "")
        }
        let dotfiles = [
            session("m1", "dotfiles", sessionClass: "cleric", agent: "claude", state: "working"),
            session("m2", "dotfiles", sessionClass: "paladin", agent: "codex"),
            session("m2-w0", "dotfiles", role: "worker", sessionClass: "paladin", agent: "codex", parent: "m2", state: "working"),
        ]
        let scry = [session("m3", "scry", sessionClass: "rogue", agent: "claude")]
            + (0..<3).map { session("m3-w\($0)", "scry", role: "worker", sessionClass: "rogue", agent: $0 == 1 ? "claude" : "codex", parent: "m3", state: "working") }
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: viewedShell)
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "ungrouped", name: "ungrouped", sessions: [shell("qm-shell-plain")]),
            TrackerRepo(id: "dotfiles", name: "dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: scry + [shell("qm-shell-viewed", color: "green")]),
            TrackerRepo(id: "other", name: "other", sessions: [shell("qm-shell-blue", color: "blue")] + (0..<extraShells).map { shell("qm-shell-extra-\($0)") }),
            TrackerRepo(id: "more", name: "more", color: "orange", sessions: (0..<extraMasters).map { session("more-\($0)", "more", sessionClass: "bard", agent: "claude") }),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// Two masters in one project: `a` with three workers and `b` with nine, so the last circle shows the "+N" count. `attachedID` is the
    /// attached session; a worker's dot goes on its master's plate.
    @MainActor
    private static func trackerCirclesView(attachedID: String?) -> some View {
        func session(_ id: String, role: String = "master", agent: String, parent: String = "", state: String = "idle") -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : "Session Title", repoName: "scry", displayColor: "indigo", sessionClass: "rogue",
                agent: agent, role: role, state: state, snippet: "Ranked exact matches and row...", parentID: parent, elapsedSeedMS: 80_000
            )
        }
        let agents = ["codex", "claude", "codex", "claude", "claude", "codex", "claude", "codex", "codex"]
        let sessions = [session("a", agent: "claude", state: "working")]
            + (0..<3).map { session("a-w\($0)", role: "worker", agent: agents[$0], parent: "a", state: $0 == 0 ? "working" : "idle") }
            + [session("b", agent: "codex")]
            + (0..<9).map { session("b-w\($0)", role: "worker", agent: agents[$0], parent: "b", state: $0 % 3 == 0 ? "working" : "idle") }
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: attachedID)
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: sessions)])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The master in the user's attached-dot mock (2026-10-26): `scry` in indigo, a bard working on "Trace events" at 02m46s, nine
    /// workers, attached. Rendered at a large scale, it sits beside the mock.
    @MainActor
    private static func attachedDotMockView() -> some View {
        func session(_ id: String, role: String, agent: String, parent: String = "") -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : "Trace events", repoName: "scry", displayColor: "indigo", sessionClass: "bard",
                agent: agent, role: role, state: "working", snippet: "Following event dispatch c...", parentID: parent, elapsedSeedMS: 166_000
            )
        }
        let agents = ["codex", "codex", "codex", "claude", "claude", "codex", "claude", "codex", "codex"]
        let sessions = [session("qm-1", role: "master", agent: "codex")]
            + agents.enumerated().map { session("qm-1-w\($0.offset)", role: "worker", agent: $0.element, parent: "qm-1") }
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "qm-1")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: sessions)])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// Every class on a master, with each agent's badge, rows of worker circles, a
    /// shell, and a master with no class, which keeps today's agent-logo disc.
    @MainActor
    private static func classTrackerView() -> some View {
        func session(_ id: String, _ repo: String, role: String = "master", sessionClass: String, agent: String, parent: String = "", state: String = "idle") -> TrackerSession {
            TrackerSession(
                id: id, title: role == "worker" ? "worker-title" : "Session Title", repoName: repo, displayColor: "indigo", sessionClass: sessionClass,
                agent: agent, role: role, state: state, snippet: "Ranked exact matches and row...", parentID: parent, elapsedSeedMS: 80_000
            )
        }
        let dotfiles = [
            session("m1", "dotfiles", sessionClass: "cleric", agent: "claude", state: "working"),
            session("m2", "dotfiles", sessionClass: "paladin", agent: "codex"),
            session("m2-w0", "dotfiles", role: "worker", sessionClass: "paladin", agent: "codex", parent: "m2", state: "working"),
            session("m2-w1", "dotfiles", role: "worker", sessionClass: "paladin", agent: "claude", parent: "m2"),
            session("m3", "dotfiles", sessionClass: "rogue", agent: "claude"),
        ] + (0..<3).map { session("m3-w\($0)", "dotfiles", role: "worker", sessionClass: "rogue", agent: $0 == 1 ? "claude" : "codex", parent: "m3", state: "working") }
        let questmaster = [
            session("m4", "questmaster", sessionClass: "druid", agent: "pi", state: "working"),
            session("m5", "questmaster", sessionClass: "barbarian", agent: "pi"),
            session("m6", "questmaster", sessionClass: "wizard", agent: "codex", state: "blocked"),
            session("m7", "questmaster", sessionClass: "bard", agent: "claude"),
            session("m8", "questmaster", sessionClass: "", agent: "codex"),
        ]
        let shell = [TrackerSession(id: "s1", title: "zsh", repoName: "scry", displayColor: "blue", agent: "shell", role: "shell", state: "idle", snippet: "")]
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "none")
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "dotfiles", name: "dotfiles", color: "lime", sessions: dotfiles),
            TrackerRepo(id: "questmaster", name: "questmaster", color: "orange", sessions: questmaster),
            TrackerRepo(id: "scry", name: "scry", color: "indigo", sessions: shell),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: .terminal)),
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The selected-session panel with the strings and the bar colour `Selected Session.svg` shows, or with no text, to
    /// compare the plate alone against the SVG's raster. With neither a portrait nor `isShell` the disc is empty.
    @MainActor
    private static func selectedSessionPanelView(withText: Bool = true, portrait: SessionPortrait? = nil, isShell: Bool = false) -> some View {
        SelectedSessionPanel(
            content: SelectedSessionPanelContent(
                title: withText ? "Improve fuzzy search ranking" : "",
                id: withText ? "qm-1789532989" : "",
                projectName: withText ? "Questmaster" : "",
                projectColor: NSColor(hex: 0x7A7AF0),
                portrait: portrait,
                isShell: isShell
            ),
            onCopyID: { _ in }
        )
        .background(AppPalette.window.swiftUI)
    }

    /// The same session banner that sits directly beneath the avatar in the tracker column.
    @MainActor
    private static func selectedSessionTagView(
        title: String = "Trace Events", id: String = "qm-1789532989", projectName: String = "scry", healthScore: Double? = nil
    ) -> some View {
        SelectedSessionTag(
            content: SelectedSessionTagContent(
                title: title, id: id, projectName: projectName, projectColor: NSColor(hex: 0x7A7AF0), healthScore: healthScore
            ),
            onCopyID: { _ in }
        )
        .frame(width: TrackerAvatarMetrics.slotWidth)
        .background(AppPalette.window.swiftUI)
    }

    /// A plate, a synthetic tall pose and the banner under its sole, to check the overflow's real layer order.
    @MainActor
    private static func trackerAvatarFrontView(sprites: TrackerAvatarSprites) -> some View {
        let content = SelectedSessionTagContent(
            title: "Tall Pose Preview", id: "qm-preview", projectName: "preview", projectColor: NSColor(hex: 0x3434A8)
        )
        return VStack(alignment: .leading, spacing: 0) {
            TrackerNameplateBackground(
                artwork: TrackerMasterPlate.artwork, rowHeight: TrackerMasterPlate.canvasSize.height,
                color: AppPalette.inert, showsCursor: false, isRecoloring: false,
                statusColor: nil, ring: .none, text: EmptyView()
            )
            TrackerAvatarSlot(pose: .callingOut, sprites: sprites)
                .zIndex(1)
            SelectedSessionTag(content: content, onCopyID: { _ in })
                .zIndex(2)
        }
        .frame(width: TrackerAvatarFrontPreviewMetrics.canvas.width, height: TrackerAvatarFrontPreviewMetrics.canvas.height, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    /// A real tracker column: scrolling plates, attached class avatar, its full-width banner, then the pinned shells.
    /// `state` and `tool` set the pose; a class without bundled art keeps the reserved slot and its session banner.
    @MainActor
    private static func trackerAvatarView(
        state: String, tool: String? = nil, sessionClass: String = "bard", showsShells: Bool = true,
        keyboardBridge: TrackerKeyboardBridge? = nil, attachedID: String? = "qm-example"
    ) -> some View {
        let attached = TrackerSession(
            id: "qm-example", title: "Trace Events", repoName: "example-app", displayColor: "orange", sessionClass: sessionClass,
            agent: "claude", role: "master", state: state, snippet: "Following event dispatch...", elapsedSeedMS: 186_000,
            cast: tool.map { TrackerCast(tool: $0, startedAt: Date(), typicalMS: 6000) }
        )
        let tools = [
            TrackerSession(id: "m1", title: "Audit aliases", repoName: "sample-tools", displayColor: "lime", sessionClass: "cleric", agent: "claude", role: "master", state: "working", snippet: "Checking aliases across...", elapsedSeedMS: 216_000),
            TrackerSession(id: "m2", title: "Scan packages", repoName: "sample-tools", displayColor: "lime", sessionClass: "paladin", agent: "codex", role: "master", state: "working", snippet: "Resolving package depen...", elapsedSeedMS: 36_000),
        ]
        let shells = showsShells ? (1...3).map { TrackerSession(id: "s\($0)", title: "Shell", repoName: "example-app", displayColor: "blue", agent: "shell", role: "shell", state: "idle", snippet: "") } : []
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: attachedID)
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [
            TrackerRepo(id: "tools", name: "sample-tools", color: "lime", sessions: tools),
            TrackerRepo(id: "example", name: "example-app", color: "orange", sessions: [attached] + shells),
        ])))
        return TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: keyboardBridge == nil ? .terminal : .tracker)),
            keyboardBridge: keyboardBridge,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }

    /// Uses the tracker's existing keyboard bridge to put its cursor on the last shell while the master stays attached.
    @MainActor
    private static func renderTrackerBannerPreview(
        sessionClass: String, showsShells: Bool = true, state: String = "idle", tool: String? = nil,
        summonFrame: Int? = nil, attachedID: String? = "qm-example", to path: String
    ) {
        let bridge = TrackerKeyboardBridge()
        let size = TrackerBannerPreviewMetrics.canvas
        let host = NSHostingView(rootView: trackerAvatarView(
            state: state, tool: tool, sessionClass: sessionClass, showsShells: showsShells, keyboardBridge: bridge, attachedID: attachedID
        ).frame(width: size.width, height: size.height))
        renderView(host, size: size, afterSettle: { host in
            if let summonFrame, let sprites = TrackerAvatarSprites.bundled()[sessionClass],
               let placement = sprites.animation.animation(for: .summoning), let loop = placement.loop,
               let rig = TrackerAvatarFrameRig(pose: .summoning, placement: placement, sprites: sprites) {
                @MainActor func avatar(in view: NSView) -> TrackerAvatarView? {
                    if let avatar = view as? TrackerAvatarView { return avatar }
                    return view.subviews.lazy.compactMap(avatar).first
                }
                if let avatar = avatar(in: host) {
                    // Hold a real authored loop instant, including the character's independently timed track.
                    let effect = loop.behind ?? loop.front
                    let step = effect?.steps.firstIndex { $0.frame == summonFrame } ?? 0
                    let elapsed = (effect?.starts[step] ?? 0) + firstDrawSeconds
                    avatar.configure(pose: nil, beat: 0, finish: nil, reduceMotion: true)
                    rig.place(in: avatar.bounds, scale: 1)
                    for (kind, layer) in [(TrackerAvatarLayer.behind, rig.behind), (.character, rig.character), (.front, rig.front)] {
                        layer.contents = loop.track(for: kind).flatMap { sprites.frame(.summoning, kind, $0.frame(at: elapsed, looping: true)) }
                    }
                    avatar.layer?.addSublayer(rig.root)
                }
            }
            guard showsShells, let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                windowNumber: 0, context: nil, characters: "G", charactersIgnoringModifiers: "G", isARepeat: false, keyCode: 5
            ) else { return }
            _ = bridge.handle(key)
        }, to: path)
    }

    @MainActor
    private static func trackerPreviewStore() -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "root-1")
        let root1 = TrackerSession(
            id: "root-1",
            title: "Refine shell aliases for faster navigation",
            repoName: "Dotfiles",
            displayColor: "lime",
            agent: "codex",
            role: "master",
            state: "working",
            snippet: "Implement request routing and recovery",
            pullRequestCounts: PullRequestCounts(open: 3, draft: 1),
            elapsedSeedMS: 5_420_000
        )
        let root2 = TrackerSession(
            id: "root-2",
            title: "Design quest progression data model",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "master",
            state: "working",
            snippet: "Update onboarding docs and reference",
            workerCount: 3,
            pullRequestCounts: PullRequestCounts(open: 2),
            elapsedSeedMS: 5_420_000
        )
        let worker = TrackerSession(
            id: "worker-1",
            title: "Add worker grouping to renderer",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "worker",
            state: "working",
            snippet: "Bash: rg -n \"sampleQuery\" src/",
            parentID: "root-2",
            elapsedSeedMS: 1_825_000
        )
        let worker2 = TrackerSession(
            id: "worker-2",
            title: "Review worker circle badges",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "pi",
            role: "worker",
            state: "blocked",
            snippet: "Waiting for permission to edit files",
            parentID: "root-2"
        )
        let worker3 = TrackerSession(
            id: "worker-3",
            title: "Check renderer error behavior",
            repoName: "Questmaster",
            displayColor: "yellow",
            agent: "codex",
            role: "worker",
            state: "stopped",
            lifecycle: "stopped",
            snippet: "Stopped after validating the changes",
            parentID: "root-2"
        )
        let root3 = TrackerSession(
            id: "root-3",
            title: "Local shell",
            repoName: "Dotfiles",
            displayColor: "lime",
            agent: "shell",
            role: "shell",
            state: "active",
            lifecycle: "active",
            snippet: "cd /tmp"
        )
        let root4 = TrackerSession(
            id: "root-4",
            title: "Trace parser slowdown in large logs",
            repoName: "Scry",
            displayColor: "magenta",
            agent: "claude",
            role: "master",
            state: "needs-input",
            snippet: "Choose whether to keep the new adapter"
        )
        let root5 = TrackerSession(
            id: "root-5",
            title: "Handle malformed capture files",
            repoName: "Scry",
            displayColor: "magenta",
            agent: "claude",
            role: "master",
            state: "error",
            snippet: "Adapter crashed while parsing"
        )
        let repos = [
            TrackerRepo(id: "dotfiles", name: "Dotfiles", color: "lime", sessions: [root1, root3]),
            TrackerRepo(id: "questmaster", name: "Questmaster", color: "yellow", sessions: [root2, worker, worker2, worker3]),
            TrackerRepo(id: "scry", name: "Scry", color: "magenta", sessions: [root4, root5]),
        ]
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: repos)))
        return store
    }

    private static func trackerColorGalleryView() -> some View {
        let displayColors = AppPalette.displayColorNames.keys.sorted().compactMap { name in
            AppPalette.displayColorNames[name].map { (name, $0) }
        }
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(displayColors + [("none", AppPalette.muted)], id: \.0) { name, color in
                HStack(spacing: 8) {
                    Text(name)
                        .font(AppFonts.monoSmall.swiftUI)
                        .foregroundStyle(AppPalette.muted.swiftUI)
                        .frame(width: 108, alignment: .leading)
                    Rectangle()
                        .fill(TrackerNameplateColor.barLightness(color).swiftUI)
                        .frame(width: 241, height: 8)
                }
                .frame(height: 13)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
    }

    private static func dockTopBarView(route: ArtifactDockRoute) -> some View {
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

    private static func artifactListView(selectMode: Bool = false, showFilter: Bool = false, suggesting: Bool = false, focused: Bool = true) -> some View {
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

    private static func artifactViewerView(lightDocument: Bool) -> some View {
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
    private struct FailingRuleListCompiler: ArtifactRuleListCompiling {
        func compileRuleList(identifier: String, encodedRules: String, completion: @escaping (WKContentRuleList?, Error?) -> Void) {
            DispatchQueue.main.async {
                completion(nil, NSError(domain: "RenderPreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "content rule list failed to compile"]))
            }
        }
    }

    /// RENDER_ONLY=dashboard-log-growth,dashboard-familiar-<class>-before,...: the dock's worker familiar before (half a master's pixel) and after (the master's), and the rows' logs
    /// growing with their pull request columns.
    @MainActor
    private static func renderFamiliarLogGrowth(to outputDir: String) {
        // A worker's familiar before (half a master's pixel, the earlier size) and after (the master's pixel), in the same pane.
        for (name, classID) in [("druid", "druid"), ("paladin", "paladin"), ("ranger", "ranger"), ("barbarian", "barbarian")] {
            for (when, factor) in [("before", CGFloat(0.5)), ("after", 1)] {
                DashboardFigureLibrary.previewFamiliarFactor = factor
                dashboardClassOverrides = ["qm-22345678-w1": classID]
                render(dashboardPreviewView(cursorRowID: "qm-22345678-w1", part: .pane), size: CGSize(width: DashboardLayout.paneWidth, height: 620), to: "\(outputDir)/dashboard-familiar-\(name)-\(when).png")
            }
        }
        DashboardFigureLibrary.previewFamiliarFactor = 1
        dashboardClassOverrides = [:]
        // The worker log growing with its row: the rows of the page with several pull requests (5 on one worker, 1 on another, none on a third), each log with many entries.
        render(dashboardPreviewView(cursorRowID: "qm-22345678", workerFeedRepeats: 4, part: .rows), size: CGSize(width: 1547, height: 1000), to: "\(outputDir)/dashboard-log-growth.png")
    }

    private static func previewHTMLArtifact(lightDocument: Bool) -> ArtifactReference {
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

    /// The Quest Log design's own quests (user-quests-modal-v2.svg), newest first within each project.
    private static let questLogWindow = CGSize(width: 1440, height: 900)

    /// A list with a realistic mix: three projects with tags on some of their quests, a few without a project, and
    /// some untagged. The first dotfiles quest carries a body (the page's titled layout).
    private static func questLogQuests(longBody: Bool = false) -> [QuestItem] {
        let rows: [(project: String, title: String, types: [String], size: String)] = [
            ("dotfiles", "Add more meta data to shell sessions", ["improvement"], "M"),
            ("dotfiles", "Restore terminal settings on login", ["bug"], "S"),
            ("dotfiles", "Share editor configs across devices", [], ""),
            ("dotfiles", "Remove unused environment variables", ["cleanup"], "S"),
            ("questmaster", "Track milestones for active quests", ["feature", "research"], "L"),
            ("questmaster", "Sort adventures by upcoming deadline", ["bug"], "S"),
            ("questmaster", "Assign party roles to teammates", ["decision"], "M"),
            ("questmaster", "Archive completed quest campaigns", [], ""),
            ("scry", "Search notes with exact phrases", ["bug", "improvement"], "S"),
            ("scry", "Filter results by source and date", [], ""),
            ("scry", "Save frequently used search filters", ["feature"], "M"),
            ("", "Pick a name for the pairing channel", ["decision"], "S"),
            ("", "Jot down the Friday demo", [], ""),
        ]
        var body = """
        The idea is to make questmaster also work well as a tmux session handler

        - If possible, connect the questmaster session name to the tmux session name
        - Use the Questmaster App logo in the place where the agent icon is
        - Maybe use different corner ornements?
        """
        if longBody {
            body += "\n\n" + (1...40).map { "- Step \($0): keep going until the page has to scroll" }.joined(separator: "\n")
        }
        var perProject: [String: Int] = [:]
        return rows.enumerated().map { index, row in
            let number = perProject[row.project, default: 0]
            perProject[row.project] = number + 1
            return QuestItem(
                id: "\(row.project.isEmpty ? "none" : row.project)-\(number)",
                content: index == 0 ? "\(row.title)\n\n\(body)" : row.title,
                types: row.types,
                size: row.size,
                projectID: row.project,
                projectName: row.project,
                createdAt: String(format: "2026-09-%02dT10:00:00Z", 28 - index),
                updatedAt: String(format: "2026-09-%02dT10:00:00Z", 28 - index)
            )
        }
    }

    /// `tab` selects a project tab, as a click or `]` would; `selecting` selects a quest.
    private static func questLogStore(longBody: Bool = false, empty: Bool = false, selecting id: String? = nil, tab projectID: String? = nil, attachments: Bool = false, focusAttachment: Bool = false) -> QuestLogStore {
        let store = QuestLogStore()
        var quests = empty ? [] : questLogQuests(longBody: longBody)
        if attachments, !quests.isEmpty { quests[0].attachments = questPreviewAttachments }
        store.sync(
            quests: quests,
            repos: [],
            projects: settingsProjects.map { TrackerProject(id: $0.name, name: $0.name, color: $0.color) }
        )
        if let projectID, let index = store.projectTabs.firstIndex(where: { $0.projectID == projectID }) {
            store.selectTab(index + 1)
        }
        if let id {
            store.select(id)
        } else if attachments, let first = quests.first {
            store.select(first.id)
        }
        if focusAttachment { store.moveAttachment(1) }
        return store
    }

    private static var questPreviewAttachments: [QuestAttachment] {
        ["class-wizard", "class-cleric", "class-ranger"].enumerated().map { index, resource in
            let path = AppSymbolStyle.resourceBundle().url(forResource: resource, withExtension: "png")?.path
                ?? "/tmp/example-app/\(resource).png"
            return QuestAttachment(id: "att-preview-\(index)", name: "filename.png", path: path, size: 1024)
        }
    }

    /// Quests across eight projects with names too long for the tab row, so it scrolls sideways; the last tab is selected.
    private static func questLogOverflowStore() -> QuestLogStore {
        let store = QuestLogStore()
        store.sync(
            quests: (1...8).map { QuestItem(id: "t\($0)", content: "Quest \($0)", types: QuestTagType.allCases.map(\.rawValue), size: "L", projectID: "t\($0)", projectName: "a-long-project-name-\($0)") },
            repos: []
        )
        store.selectTab(store.tabTitles.count - 1)
        return store
    }

    /// A filter holding the tokens, each typed and accepted as the field takes it; `typing` leaves an unfinished
    /// query in the field so its suggestions open.
    @MainActor
    private static func questLogFilter(tokens: [String] = [], typing: String? = nil) -> QuestLogFilter {
        let filter = QuestLogFilter()
        filter.update(tracker: TrackerSnapshot(repos: [], quests: questLogQuests()))
        for token in tokens {
            filter.setQuery(token)
            filter.acceptSuggestion()
        }
        if let typing {
            filter.setQuery(typing)
        }
        return filter
    }

    /// The Quest Log over the main shell, as the window draws it.
    @MainActor
    static func questLogWindowView() -> NSView {
        let size = CGSize(width: 1400, height: 900)
        let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
        let stack = InWindowModalStack()
        stack.presentQuestLog(questLogModal(questLogStore()))
        (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
        return shell
    }

    /// The New Session form in one of the design's states (new-session-init.svg, new-session.svg), or
    /// on a model that reports no effort levels.
    enum NewSessionPreview {
        case initial
        case agentsLoading
        case agentsDisabled
        case agentAvailabilityFailed
        /// Searching the model field ("opus" typed, its match listed).
        case filled
        /// The model field focused in SELECT: no list, e cycles the effort.
        case modelSelect
        /// The agent tab row focused.
        case tabsFocused
        case noEffort
        /// The title focused, the class on Random (the default) or chosen (cleric: six ⌃e from Random).
        case classRandom
        case classChosen
    }

    @MainActor
    private static func newSessionView(_ preview: NewSessionPreview) -> some View {
        var model = NewSessionFormModel(initialPath: "", initialFocus: .path)
        let state = NewSessionViewState(model: model)
        // Stand-ins for what the serve models/reasoning_efforts topics resolve at runtime.
        let claudeModels = ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5"].map { SessionModelOption(modelID: $0) }
        let levels = ["low", "medium", "high", "xhigh", "max"]
        switch preview {
        case .initial:
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "medium")
            state.paths.show(["/Users/aleksi.tuominen/Code", "/Users/aleksi.tuominen/Code/Scry", "/Users/aleksi.tuominen/Code/Questmaster"])
        case .agentsLoading:
            model.beginAgentAvailabilityLoad()
        case .agentsDisabled:
            model.setEnabledAgents([])
        case .agentAvailabilityFailed:
            model.failAgentAvailabilityLoad()
        case .filled:
            model.path = "/Users/aleksi.tuominen/Code"
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .model
            model.startModelSearch(.seed("o"))
            model.typeModel("opus")
        case .modelSelect:
            model.path = "/Users/aleksi.tuominen/Code"
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .model
        case .tabsFocused:
            model.path = "/Users/aleksi.tuominen/Code"
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "medium")
            model.focusedField = .agent
        case .noEffort:
            model.path = "/Users/aleksi.tuominen/Code/questmaster"
            model.focusedField = .agent
            model.cycleSelection(-1)
            model.setModelOptions([SessionModelOption(modelID: "local-model")], defaultModel: "local-model")
            model.setEffortOptions([])
            model.focusedField = .model
        case .classRandom, .classChosen:
            model.path = "/Users/aleksi.tuominen/Code"
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-opus-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .title
            if preview == .classChosen {
                for _ in 0..<6 {
                    model.cycleSessionClass()
                }
            }
        }
        state.model = model
        return newSessionRoot(state)
    }

    /// color-input.svg's state: the search emptied, the list open on orange, teal and magenta, and the
    /// swatch on the selected indigo; or, `previewing`, after ↓ to teal.
    @MainActor
    private static func colorInputView(previewing: Bool) -> some View {
        var model = ColorFieldModel(colors: ["orange", "teal", "magenta", "indigo"], selected: "indigo")
        model.startSearch(.seed(""))
        if previewing {
            model.moveHighlight(1)
        }
        return ColorField(model: .constant(model), focusNonce: 0, focused: true, onClickText: {}, onSwatchClick: {})
            .frame(width: 500)
            .padding(.leading, 2)
            .frame(width: 504, height: 151, alignment: .topLeading)
            .floatingDropdownHost()
            .background(AppPalette.panel.swiftUI)
    }

    /// An edit sheet at the top of a canvas tall enough for its colour list, which hangs past the sheet.
    private static let editCanvas = CGSize(width: ModalFormMetrics.editWidth, height: 300)

    @MainActor
    private static func editSheetCanvas<Sheet: View>(_ sheet: Sheet) -> some View {
        sheet
            .frame(width: editCanvas.width, height: editCanvas.height, alignment: .top)
            .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func newSessionRoot(_ state: NewSessionViewState) -> some View {
        NewSessionRootView(
            state: state,
            onFocusChanged: { _ in },
            onPathChanged: {},
            onModelChanged: {},
            onSelectPath: { _ in },
            onSelectModel: { _ in },
            onSelectAgent: { _ in },
            onCycleEffort: {},
            onCycleClass: {},
            onCreate: {},
            onCancel: {}
        )
        .frame(width: NewSessionSheetModel.sheetSize.width, height: NewSessionSheetModel.sheetSize.height)
        .scoopedPanel()
    }

    /// `loading` leaves every picker's options unanswered, so each shows its skeleton.
    @MainActor
    private static func settingsView(loading: Bool = false, searchField: RoleDefaultField? = nil, disabledAgent: String? = nil) -> some View {
        let modelClient: ServeModelSuggesting = loading ? SettingsPreviewStalledClient() : SettingsPreviewModelClient()
        let effortClient: ServeReasoningEffortSuggesting = loading ? SettingsPreviewStalledClient() : SettingsPreviewEffortClient()
        let mutationClient = SettingsPreviewMutationClient(disabledAgent: disabledAgent)
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: mutationClient,
                modelClient: searchField != nil ? nil : modelClient,
                effortClient: searchField != nil ? nil : effortClient,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.applyAvailability(mutationClient.configuration)
        if let searchField {
            for role in RoleDefaultsSettingsModel.roles {
                model.state.setModelOptions([
                    SessionModelOption(modelID: "example-standard"),
                    SessionModelOption(modelID: "example-fast"),
                    SessionModelOption(modelID: "example-provider/example-extended-20260101", reportedName: "Example Extended"),
                ], defaultModel: "example-standard", agent: model.state.selectedAgent, role: role)
                model.state.setEffortOptions(["low", "medium", "high", "max"], defaultLevel: "medium", agent: model.state.selectedAgent, role: role)
            }
            model.search(role: "master", field: searchField)
        }
        return SettingsSheetView(model: model)
    }

    @MainActor
    private static func tmuxSettingsView() -> some View {
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.tmux.details = TmuxSettingsModel(status: TmuxConfigStatus(
            config: "/tmp/example/tmux/questmaster.conf", enforced: "/tmp/example/tmux/enforced.questmaster.conf",
            effectiveLabel: "questmaster", running: true, startedUnix: 1_793_872_800, sessions: 1,
            editedSinceStart: true, enforcedPending: true, templateVersion: 1, builtinTemplateVersion: 3
        ))
        model.selectSection(.tmux)
        return SettingsSheetView(model: model)
    }

    /// A Settings page opened on `section`, over the preview's stand-in clients: the Display page, which the fixtures above
    /// don't open.
    @MainActor
    private static func settingsSectionView(_ section: SettingsSection) -> some View {
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.selectSection(section)
        return SettingsSheetView(model: model)
    }

    /// settings-projects-mock.png's projects, with their colours; the paths sit under this machine's home directory, so
    /// they show as `~`.
    private static let settingsProjects: [TrackerProject] = {
        let home = NSHomeDirectory()
        return [
            TrackerProject(id: "repo-code", name: "Code", defaultName: "Code", path: home + "/Code", color: "sky"),
            TrackerProject(id: "repo-dotfiles", name: "dotfiles", defaultName: "dotfiles", path: home + "/Code/dotfiles", color: "lime"),
            TrackerProject(id: "repo-questmaster", name: "questmaster", defaultName: "questmaster", path: home + "/Code/questmaster", color: "orange"),
            TrackerProject(id: "repo-scry", name: "scry", defaultName: "scry", path: home + "/Code/scry", color: "violet"),
            TrackerProject(id: "repo-portfolio", name: "portfolio", defaultName: "github.io", path: home + "/Code/alexivison.github.io", color: "teal"),
        ]
    }()

    /// Edit Project shows the name and colour; Add Project the path above them.
    private static func projectEditSize(fields: Int) -> CGSize {
        CGSize(width: ModalFormMetrics.editWidth, height: ModalFormMetrics.height(fields: fields))
    }

    /// Folders that hold sessions but belong to no project: one with several sessions, one with a single session, and one
    /// under home, so the paths show as `~`.
    private static let settingsUnlistedFolders: [TrackerUnlistedFolder] = {
        let home = NSHomeDirectory()
        return [
            TrackerUnlistedFolder(path: home + "/Code/scratch-notes", sessionCount: 3),
            TrackerUnlistedFolder(path: home + "/Downloads/build-logs", sessionCount: 1),
            TrackerUnlistedFolder(path: "/opt/tools/exports", sessionCount: 2),
        ]
    }()

    /// The Projects section with the second project highlighted, and arrange mode on when `arranging`.
    @MainActor
    private static func projectsSettingsView(arranging: Bool = false, folders: [TrackerUnlistedFolder] = []) -> some View {
        let runtime = RuntimeStore(sourceLabel: "preview")
        runtime.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [], projects: settingsProjects, unlistedFolders: folders)))
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: runtime
            ),
            dismiss: {}
        )
        model.selectSection(.projects)
        if arranging {
            model.projects.highlightRow(2)
            model.projects.beginArrange()
        }
        return SettingsSheetView(model: model)
    }

    /// The states the instructions pages are rendered in.
    enum InstructionsPreviewState {
        /// Files read, nothing typed.
        case clean
        /// Text typed over the file, not saved.
        case dirty
        /// Text typed over a file that then changed on disk.
        case conflict
    }

    /// A runtime for the instructions pages: one master attached, so Open in editor is enabled, a general Master file, and the
    /// third project with a shared file. The revs say which text the files hold.
    @MainActor
    private static func instructionsPreviewRuntime(masterRev: String = "m1", projectRev: String = "p1") -> RuntimeStore {
        let runtime = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "qm-m1")
        apply(instructionsPreviewSnapshot(masterRev: masterRev, projectRev: projectRev), to: runtime)
        return runtime
    }

    @MainActor
    private static func apply(_ update: RuntimeUpdate, to runtime: RuntimeStore) {
        runtime.apply(update)
    }

    @MainActor
    private static func instructionsPreviewSnapshot(masterRev: String, projectRev: String) -> RuntimeUpdate {
        let master = TrackerSession(id: "qm-m1", title: "Main", repoName: "example-app", role: "master", parentID: "")
        let projects = settingsProjects.enumerated().map { index, project in
            TrackerProject(
                id: project.id,
                name: project.name,
                defaultName: project.defaultName,
                path: project.path,
                color: project.color,
                instructions: index == 2 ? InstructionsPresence(shared: true) : .none,
                instructionsRevs: index == 2 ? InstructionsRevs(shared: projectRev) : .none
            )
        }
        return RuntimeUpdate(tracker: TrackerSnapshot(
            repos: [TrackerRepo(id: "example-app", name: "example-app", color: "indigo", sessions: [master])],
            projects: projects,
            unlistedFolders: [],
            instructions: InstructionsPresence(master: true),
            instructionsRevs: InstructionsRevs(master: masterRev)
        ))
    }

    /// Settings > Instructions: the three general slots, the keys on the Master field. `dirty` has unsaved text typed over the
    /// Master file; `conflict` has the Master file changed on disk under that text.
    @MainActor
    private static func instructionsSettingsView(_ state: InstructionsPreviewState = .clean) -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        model.selectSection(.instructions)
        model.instructionsPage.moveStop(by: 1)
        let settle: (NSView) -> Void = { _ in
            guard state != .clean else {
                return
            }
            model.instructionsPage.actions.setText(InstructionsPreviewClient.masterText + "Prefer a failing test first.\n", audience: .master, scope: .general)
            if state == .conflict {
                client.masterChangedOnDisk()
                apply(instructionsPreviewSnapshot(masterRev: "m2", projectRev: "p1"), to: runtime)
            }
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// The Projects list while a project's instructions have unsaved text: the gold dot on its row and on the Projects tab.
    @MainActor
    private static func projectsDirtyView() -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        // The slot is read when its page opens; the text is typed over it, and the list shown, once the read has landed.
        model.selectSection(.project(settingsProjects[2].id))
        let settle: (NSView) -> Void = { _ in
            model.projectSettings.instructions.setText(
                InstructionsPreviewClient.projectText + "Open draft PRs only.\n", audience: .shared, scope: model.projectSettings.instructionsScope
            )
            model.selectSection(.projects)
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// A project's settings page, with the third project open: its one Shared instructions field, with the keys on it.
    @MainActor
    private static func projectSettingsView(_ state: InstructionsPreviewState = .clean) -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        model.selectSection(.project(settingsProjects[2].id))
        model.projectSettings.moveStop(by: 2)
        let settle: (NSView) -> Void = { _ in
            guard state != .clean else {
                return
            }
            model.projectSettings.instructions.setText(
                InstructionsPreviewClient.projectText + "Open draft PRs only.\n", audience: .shared, scope: model.projectSettings.instructionsScope
            )
            if state == .conflict {
                client.projectChangedOnDisk()
                apply(instructionsPreviewSnapshot(masterRev: "m1", projectRev: "p2"), to: runtime)
            }
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// The Add Project sheet, with no path typed yet.
    @MainActor
    private static func projectEditView() -> some View {
        ProjectEditSheetView(
            presentation: ProjectEditPresentation(draft: ProjectEditDraft.adding(), mutationClient: SettingsPreviewMutationClient()),
            dismiss: {}
        )
    }

    enum NewQuestPreview {
        /// new-quest-init.svg: empty.
        case empty
        /// new-quest.svg: a path typed, its directories listed.
        case typingPath
        /// user-new-quest-project-search.png: "questm" typed, the matching project listed.
        case searchingProjects
        /// edit-quest-no-tags.png: Edit Quest for a quest with no types and no size.
        case editNoTags
        /// edit-quest-tags.png: three types chosen and a size, the types field not focused.
        case editTagged
        /// edit-quest-tags-open.png: the types field focused with no query: its dropdown lists the types still open.
        case editTagsOpen
        /// edit-quest-tags-search.png: the types field focused with "e" typed: the dropdown lists the open types it matches.
        case editTagsSearching
        /// edit-quest-all-types.png: every type chosen, so the dropdown has no rows and does not show.
        case editAllTypes
        /// edit-quest-size-focused.png: the size select focused, reading "Size: M".
        case editSizeFocused

        /// The quest's tags for an Edit Quest preview; nil for New Quest.
        var editedTags: (types: [String], size: String)? {
            switch self {
            case .empty, .typingPath, .searchingProjects:
                return nil
            case .editNoTags:
                return (types: [], size: "")
            case .editTagged, .editTagsOpen, .editTagsSearching, .editSizeFocused:
                return (types: ["bug", "feature", "research"], size: "M")
            case .editAllTypes:
                return (types: QuestTagType.allCases.map(\.rawValue), size: "L")
            }
        }
    }

    @MainActor
    private static func newQuestSheetView(_ preview: NewQuestPreview = .empty, attachments: Bool = false, focusAttachment: Bool = false, attachmentNames: [String]? = nil) -> some View {
        let code = (NSHomeDirectory() as NSString).appendingPathComponent("Code")
        let projects = ["questmaster", "scry", "dotfiles"].map { name in
            NewQuestProjectOption(projectID: "\(code)/\(name)/.git", projectPath: "\(code)/\(name)", projectName: name)
        }
        let edited = preview.editedTags
        let sheet = NewQuestSheetModel(
            presentation: NewQuestSheetPresentation(
                projects: projects,
                initialProject: edited == nil ? nil : projects[0],
                initialContent: preview == .empty ? "" : "Add more meta data to shell sessions",
                initialTypes: edited?.types ?? [],
                initialSize: edited?.size ?? "",
                initialAttachments: attachments && edited != nil ? Array(questPreviewAttachments.prefix(2)) : [],
                questID: edited == nil ? "" : "qst-1",
                sessionID: "",
                mutationClient: SettingsPreviewMutationClient(),
                directoryClient: nil,
                onSuccess: {}
            ),
            dismiss: {}
        )
        if attachments {
            let pending = edited == nil ? questPreviewAttachments : Array(questPreviewAttachments.suffix(1))
            sheet.form.addAttachmentPaths(pending.map(\.path))
        }
        if let attachmentNames {
            sheet.form.addAttachmentPaths(attachmentNames.map { "/tmp/example-app/\($0)" })
            sheet.focusAttachment(.chooseFiles)
        }
        if focusAttachment, let first = sheet.form.attachments.first { sheet.focusAttachment(.stored(first.id)) }
        switch preview {
        case .empty, .editNoTags, .editTagged, .editAllTypes:
            break
        case .typingPath:
            sheet.form.startProjectSearch(.seed("/Users/aleksi.tuo"))
            sheet.paths.show(["/Users/aleksi.tuominen/Code", "/Users/aleksi.tuominen/Code/Scry", "/Users/aleksi.tuominen/Code/Questmaster"])
        case .searchingProjects:
            sheet.form.startProjectSearch(.seed("questm"))
        case .editTagsOpen:
            sheet.form.focusedField = .tags
        case .editTagsSearching:
            sheet.form.focusedField = .tags
            sheet.form.tags.typeQuery("e")
        case .editSizeFocused:
            sheet.form.focusedField = .size
        }
        return NewQuestSheetView(model: sheet)
    }

    @MainActor
    private static func newSessionSheetView(title: String = "", path: String = "/Users/aleksi.tuominen/Code/questmaster") -> some View {
        let presenter = NewSessionSheetPresenter()
        presenter.present(initialPath: path, initialTitle: title, mutationClient: NewSessionPreviewMutationClient(), directoryClient: nil, onSuccess: { _ in })
        return NewSessionSheetView(presentation: presenter.presentation!, dismiss: {})
    }

    /// Records a real animation: lays `root` out in an off-screen window, runs `start`, then snapshots the window
    /// every 1/`fps` s for `duration` s into `<dir>/<name>-frames/NNN.png`. Only runs when RENDER_ONLY names it.
    /// `capturesLayers` snapshots Core Animation's presentation layers (`captureLayers`, so `root` must be a plain view),
    /// which is the only place an animation it runs itself shows its in-between values; `cacheDisplay` draws the model values.
    @MainActor
    private static func recordAnimation(_ name: String, root: NSView, size: CGSize, crop: CGRect, duration: Double, fps: Double = 30, capturesLayers: Bool = false, to dir: String, start: () -> Void) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RENDER_ONLY"]?.split(separator: ",").contains(Substring(name)) == true else {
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

    /// The selected class's authored idle and a forced stencil blink, sampled frame by frame into a GIF.
    /// Only runs when RENDER_ONLY names `tracker-avatar-idle-motion`; AVATAR_CLASS selects the class.
    @MainActor
    private static func recordTrackerAvatarMotion(to dir: String) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RENDER_ONLY"]?.split(separator: ",").contains("tracker-avatar-idle-motion") == true else {
            return
        }
        let classID = environment["AVATAR_CLASS"] ?? "bard"
        guard let sprites = TrackerAvatarSprites.bundled()[classID] else {
            print("RenderPreview: no sprites for \(classID)")
            return
        }
        let scale = CGFloat(Int(environment["RENDER_SCALE"] ?? "") ?? 2)
        let priorReduceMotion = Motion.reducesMotion
        Motion.reducesMotion = { false }
        defer { Motion.reducesMotion = priorReduceMotion }
        warmUpFirstWindow()
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = AppPalette.window.cgColor
        let avatar = TrackerAvatarView(frame: container.bounds)
        avatar.sprites = sprites
        avatar.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: false)
        container.addSubview(avatar)
        let window = HeadlessWindow(size: size, scale: scale)
        window.contentView = container
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let framesPerSecond = 30.0
        let authoredPeriod = sprites.animation.idle?.breathing?.period ?? sprites.animation.animation(for: .idle)?.loop?.seconds ?? 1.6
        let sampleSeconds = max(6, authoredPeriod * Motion.slowdown * 2)
        let began = Date()
        var frames: [CGImage] = []
        var index = 0
        var blinkVisible = false
        while Date().timeIntervalSince(began) < sampleSeconds {
            RunLoop.current.run(until: began.addingTimeInterval(Double(index) / framesPerSecond))
            let elapsed = Date().timeIntervalSince(began)
            let shouldShowBlink = elapsed >= 1 && elapsed < 1 + TrackerAvatarDesign.blinkClosedSeconds
            if shouldShowBlink != blinkVisible {
                avatar.showEyelids(shouldShowBlink)
                blinkVisible = shouldShowBlink
            }
            if let frame = captureLayers(of: container, scale: scale) {
                frames.append(frame)
            }
            index += 1
        }
        RingPreview.writeGIF(frames, to: "\(dir)/tracker-avatar-idle-motion-\(classID).gif")
        window.orderOut(nil)
        print("RenderPreview: recorded \(frames.count) \(classID) avatar frames")
    }

    /// A bard master's session as the tracker payload decodes it, for the avatar's preview timelines.
    private static func avatarPreviewSession(
        id: String,
        state: String = "working",
        parentID: String = "",
        sessionClass: String? = avatarPreviewClass,
        tool: String? = nil,
        exchange: (kind: String, at: String)? = nil,
        subagents: Int = 0
    ) -> TrackerSession {
        var fields: [String: Any] = [
            "id": id, "title": id, "status": "active", "state": state, "agent": "claude",
            "parent_id": parentID, "worker_count": 0, "elapsed_ms": 0,
        ]
        if let sessionClass {
            fields["class"] = sessionClass
        }
        if let tool {
            fields["cast"] = ["tool": tool, "started_at": "2026-10-28T09:00:00Z", "typical_ms": 0]
        }
        if let exchange {
            fields["last_exchange"] = ["kind": exchange.kind, "at": exchange.at]
        }
        fields["active_subagents"] = subagents
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(TrackerSession.self, from: data)
    }

    /// The avatar's own slot, reading the pose from the stage the way the tracker does.
    private struct TrackerAvatarSlotPreview: View {
        let stage: TrackerAvatarStage

        var body: some View {
            TrackerAvatarSlot(pose: stage.pose, sprites: stage.sprites, fidget: stage.fidget, beat: stage.beat, finish: stage.finish, enter: stage.enter)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(AppPalette.window.swiftUI)
        }
    }

    /// The bard's sprites for the avatar previews, read from the app bundle. Without them a preview draws no avatar.
    @MainActor
    private static func previewBardSprites() -> TrackerAvatarSprites? {
        TrackerAvatarSprites.bundled()[avatarPreviewClass]
    }

    /// The class the avatar timelines and the all-poses render draw: the bard, or `AVATAR_CLASS` when it names another.
    private static var avatarPreviewClass: String {
        ProcessInfo.processInfo.environment["AVATAR_CLASS"] ?? "bard"
    }

    /// How long the recorder lets the tracker draw the first pose before its first frame: a run-loop turn is enough.
    private static let firstDrawSeconds: TimeInterval = 0.05

    /// One avatar timeline, recorded at real speed from the stage: each step drives the stage at its offset from the start.
    /// `AVATAR_CLASS` picks the class. Only runs when RENDER_ONLY names it.
    @MainActor
    private static func recordTrackerAvatarTimeline(_ name: String, seconds: Double, steps: [(Double, (TrackerAvatarStage) -> Void)], to dir: String) {
        guard ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains(Substring(name)) == true else {
            return
        }
        let stage = TrackerAvatarStage()
        // The capture is the container's own bounds, so the room under the slot keeps a circle that hangs below its feet.
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight + AvatarPreviewMetrics.overhangRoom)
        let host = NSHostingView(rootView: TrackerAvatarSlotPreview(stage: stage))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = NSRect(x: 0, y: 0, width: TrackerAvatarMetrics.slotWidth, height: size.height)
        host.autoresizingMask = [.height]
        container.addSubview(host)
        recordAnimation(name, root: container, size: size, crop: CGRect(origin: .zero, size: size), duration: seconds, capturesLayers: true, to: dir) {
            // The first pose lands before the first frame, and a turn of the run loop lets the tracker draw it, so frame 0 shows
            // the rig and not an empty slot. The later steps run on their timers.
            for (offset, step) in steps where offset == 0 {
                step(stage)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(firstDrawSeconds))
            for (offset, step) in steps where offset > 0 {
                Timer.scheduledTimer(withTimeInterval: offset, repeats: false) { _ in
                    step(stage)
                }
            }
        }
    }

    @MainActor
    private static func recordTrackerAvatarRound2(to dir: String) {
        let master = avatarPreviewSession(id: "qm-m1")
        let channelling = avatarPreviewSession(id: "qm-m1", tool: "Bash")
        let studying = avatarPreviewSession(id: "qm-m1", tool: "Read")
        let done = avatarPreviewSession(id: "qm-m1", state: "done")
        let worker = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil)
        let instructed = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", "2026-10-28T09:00:00Z"))
        let reported = avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("report", "2026-10-28T09:00:00Z"))
        func feed(_ sessions: [TrackerSession]) -> (TrackerAvatarStage) -> Void {
            { $0.observe(sessions: sessions, attachedID: "qm-m1") }
        }
        recordTrackerAvatarTimeline("avatar-channelling-effects", seconds: 6, steps: [(0, feed([channelling]))], to: dir)
        recordTrackerAvatarTimeline("avatar-pose-switch", seconds: 2.5, steps: [(0, feed([studying])), (0.5, feed([channelling]))], to: dir)
        // The cast loops for its hold, plays its finish once, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-cast-finish", seconds: 4, steps: [(0, feed([channelling])), (2, feed([master]))], to: dir)
        // A cast that finishes with the studying art: the loop, its two finish frames, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-studying-finish", seconds: 4, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", tool: "Read")])), (2, feed([master]))], to: dir)
        // A cast that holds one finish frame: inscribing shows f4 for the whole finish, then pondering snaps in.
        recordTrackerAvatarTimeline("avatar-inscribing-finish", seconds: 4, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", tool: "Edit")])), (2, feed([master]))], to: dir)
        recordTrackerAvatarTimeline("avatar-bow-oneshot", seconds: 4.5, steps: [(0, feed([master])), (0.5, feed([done]))], to: dir)
        // A message plays the release, and a report the catch as it arrives.
        recordTrackerAvatarTimeline("avatar-message-release", seconds: 3, steps: [(0, feed([master, worker])), (0.5, feed([master, instructed]))], to: dir)
        recordTrackerAvatarTimeline("avatar-report-catch", seconds: 3.5, steps: [(0, feed([master, worker])), (0.5, feed([master, reported]))], to: dir)
        let watching = avatarPreviewSession(id: "qm-m1", state: "done", subagents: 1)
        recordTrackerAvatarTimeline("avatar-subagent-scry", seconds: 5, steps: [(0, feed([avatarPreviewSession(id: "qm-m1", subagents: 1)])), (2, feed([watching])), (4, feed([avatarPreviewSession(id: "qm-m1", state: "done")]))], to: dir)
        let casting = avatarPreviewSession(id: "qm-m1", tool: "TodoWrite")
        recordTrackerAvatarTimeline("avatar-spellsong-frames", seconds: 2, steps: [(0, feed([casting]))], to: dir)
        // Two messages in a row, to two workers: the second release queues behind the first and must play its lead-in again.
        let firstMessaged = "2026-10-28T09:00:00Z"
        let secondMessaged = "2026-10-28T09:00:01Z"
        let quietWorker = avatarPreviewSession(id: "qm-w2", parentID: "qm-m1", sessionClass: nil)
        recordTrackerAvatarTimeline("avatar-double-release", seconds: 3.5, steps: [
            (0, feed([master, worker, quietWorker])),
            (0.5, feed([master, avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", firstMessaged)), quietWorker])),
            (0.9, feed([master, avatarPreviewSession(id: "qm-w1", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", firstMessaged)),
                        avatarPreviewSession(id: "qm-w2", parentID: "qm-m1", sessionClass: nil, exchange: ("instructions", secondMessaged))])),
        ], to: dir)
    }

    /// Every avatar pose in turn on one view, each held for `allPosesHoldSeconds`: loops cycle, one-shots play once and rest on
    /// their follow-through, and Idle breathes. Only runs when RENDER_ONLY names `avatar-all-poses`.
    @MainActor
    private static func recordTrackerAvatarAllPoses(to dir: String) {
        guard ProcessInfo.processInfo.environment["RENDER_ONLY"]?.split(separator: ",").contains("avatar-all-poses") == true else {
            return
        }
        let poses: [TrackerAvatarPose] = [
            .pondering, .studying, .inscribing, .channelling, .scrying, .spellsong, .callingOut,
            .release, .summoning, .catching, .bow, .idle,
        ]
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight + AvatarPreviewMetrics.overhangRoom)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        // The slot sits at the top of the container, so the room below it is captured with any overhang.
        let avatar = TrackerAvatarView(frame: NSRect(x: 0, y: size.height - TrackerAvatarMetrics.slotHeight, width: size.width, height: TrackerAvatarMetrics.slotHeight))
        avatar.sprites = previewBardSprites()
        container.addSubview(avatar)
        recordAnimation("avatar-all-poses", root: container, size: size, crop: CGRect(origin: .zero, size: size), duration: Double(poses.count) * allPosesHoldSeconds, capturesLayers: true, to: dir) {
            // The first pose lands before the first frame, as the timelines do, so frame 0 is the pose and not an empty slot.
            avatar.configure(pose: poses[0], beat: 0, finish: nil, reduceMotion: false)
            RunLoop.current.run(until: Date().addingTimeInterval(firstDrawSeconds))
            for (index, pose) in poses.enumerated().dropFirst() {
                Timer.scheduledTimer(withTimeInterval: Double(index) * allPosesHoldSeconds, repeats: false) { _ in
                    avatar.configure(pose: pose, beat: 0, finish: nil, reduceMotion: false)
                }
            }
        }
    }

    /// How long each pose is shown in the all-poses recording: long enough for a cast to play out and rest.
    private static let allPosesHoldSeconds: TimeInterval = 2

    /// Still renders for the avatar's art settings: idle with its eyelids shown over the eyes, and with them open.
    @MainActor
    private static func renderTrackerAvatarStills(to dir: String) {
        let size = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let avatar = TrackerAvatarView(frame: NSRect(origin: .zero, size: size))
        avatar.sprites = previewBardSprites()
        avatar.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: true)
        avatar.showEyelids(true)
        renderView(avatar, size: size, to: "\(dir)/tracker-avatar-idle-eyelids.png")
        let open = TrackerAvatarView(frame: NSRect(origin: .zero, size: size))
        open.sprites = previewBardSprites()
        open.configure(pose: .idle, beat: 0, finish: nil, reduceMotion: true)
        renderView(open, size: size, to: "\(dir)/tracker-avatar-idle-eyes-open.png")
        renderSummonClearance(to: dir)
    }

    /// The summoning slot with the gap under it and a shell row's top edge in the gap's place: the rune circle hangs below the
    /// feet, so it should stay in the gap, clear of the shell row (drawn as an outline so any overlap shows).
    @MainActor
    private static func renderSummonClearance(to dir: String) {
        let slotSize = CGSize(width: TrackerAvatarMetrics.slotWidth, height: TrackerAvatarMetrics.slotHeight)
        let view = VStack(spacing: 0) {
            TrackerAvatarSlot(pose: .summoning, sprites: previewBardSprites())
                .frame(width: slotSize.width, height: slotSize.height)
            Color.clear
                .frame(height: TrackerListMetrics.verticalPadding)
            Rectangle()
                .stroke(Color.red, lineWidth: AvatarPreviewMetrics.outlineWidth)
                .frame(height: AvatarPreviewMetrics.shellStandIn)
        }
        .frame(width: slotSize.width, height: slotSize.height + TrackerListMetrics.verticalPadding + AvatarPreviewMetrics.shellStandIn, alignment: .topLeading)
        .background(AppPalette.window.swiftUI)
        render(view, size: CGSize(width: slotSize.width, height: slotSize.height + TrackerListMetrics.verticalPadding + AvatarPreviewMetrics.shellStandIn), to: "\(dir)/tracker-avatar-summon-clearance.png")
    }

    private enum AvatarPreviewMetrics {
        /// Room under the slot in the recordings: the rune circle hangs about 23 pt below the baseline.
        static let overhangRoom: CGFloat = 30
        static let shellStandIn: CGFloat = 43
        static let outlineWidth: CGFloat = 1
    }

    @MainActor
    private enum TrackerAvatarFrontPreviewMetrics {
        static var canvas: CGSize { TrackerAvatarOverflowFixture.canvas }
    }

    private enum TrackerBannerPreviewMetrics {
        static let canvas = CGSize(width: 340, height: 960)
    }

    @MainActor
    private static func recordQuestLogAnimations(to dir: String) {
        let size = CGSize(width: 1400, height: 900)
        // The Quest Log centred in the window, with 30pt of the scrim around it.
        let modalCrop = CGRect(x: 220, y: 30, width: 960, height: 840)
        do {
            let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
            let stack = InWindowModalStack()
            (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
            // The Quest Log at its fit is 1280 x 860 in this window: the crop takes all of it, with the scrim around.
            recordAnimation("quest-log-open-gif", root: shell, size: size, crop: CGRect(x: 40, y: 10, width: 1320, height: 880), duration: 0.75 * Motion.slowdown, capturesLayers: true, to: dir) {
                stack.presentQuestLog(questLogModal(questLogStore()))
            }
        }
        do {
            // The log opens, then Abandon's confirmation fades in over it and back out; the log stays put.
            let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
            let stack = InWindowModalStack()
            (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
            let slow = Motion.slowdown
            recordAnimation("confirm-fade-gif", root: shell, size: size, crop: modalCrop, duration: 1.6 * slow, to: dir) {
                stack.presentQuestLog(questLogModal(questLogStore()))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * slow) {
                    stack.present(id: "confirm", AnyView(DestructiveConfirmationSheetView(spec: .deleteQuests(count: 1), onDecision: { _ in })))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2 * slow) { stack.dismiss(id: "confirm") }
            }
        }
    }

    /// The real window with `modal` presented the way the app presents it: the shell and the in-window modal
    /// host, with `modal` on top of the stack (pushed after the Quest Log when `overQuestLog`).
    @MainActor
    private static func modalWindowView(size: CGSize = CGSize(width: 1400, height: 900), overQuestLog: Bool = false, _ modal: some View) -> NSView {
        let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
        let stack = InWindowModalStack()
        if overQuestLog {
            stack.presentQuestLog(questLogModal(questLogStore()))
        }
        stack.present(id: "preview", AnyView(modal))
        (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
        return shell
    }

    @MainActor
    private static func questLogModal(_ store: QuestLogStore) -> QuestLogModal {
        store.open()
        return QuestLogModal(store: store, filter: questLogFilter(), pageScroll: QuestLogPageScroll(), onCommand: { _ in })
    }

    private static func confirmationView() -> some View {
        DestructiveConfirmationSheetView(
            spec: .deleteSession(sessionID: "qm-1783901769"),
            onDecision: { _ in }
        )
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

    @MainActor
    private static func render<V: View>(_ view: V, size: CGSize, autoHeight: Bool = false, to path: String) {
        // ImageRenderer can't host NSViewRepresentable-backed controls (text
        // fields, prompt editor) correctly off-screen — they render as an
        // opaque placeholder. A real (off-screen-positioned) window + the
        // classic AppKit view-snapshot API handles them properly since the
        // views get an actual window/layer to draw into.
        let environment = ProcessInfo.processInfo.environment
        if let only = environment["RENDER_ONLY"], !only.split(separator: ",").contains(where: { path.hasSuffix("/\($0).png") }) {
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
    private static func warmUpFirstWindow() {
        guard !didWarmUp else { return }
        didWarmUp = true
        let window = HeadlessWindow(size: CGSize(width: 10, height: 10))
        window.show()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        window.close()
    }

    @MainActor
    private static func renderView(_ hostingView: NSView, size: CGSize, autoHeight: Bool = false, afterSettle: ((NSView) -> Void)? = nil, to path: String) {
        let environment = ProcessInfo.processInfo.environment
        if let only = environment["RENDER_ONLY"], !only.split(separator: ",").contains(where: { path.hasSuffix("/\($0).png") }) {
            return
        }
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

/// Stand-in clients for `settingsView()` — same idea as `newSessionView()`'s
/// manually-seeded state, but the Settings sheet owns its client references
/// directly rather than accepting pre-populated state, so previewing it means
/// answering the sheet's own fetches with a plausible model/effort per agent.
private final class SettingsPreviewMutationClient: ServeMutationSending {
    let configuration: AgentAvailability

    init(disabledAgent: String? = nil) {
        let defaults: [String: [String: AgentAvailability.RoleDefault]] = [
            "claude": [
                "master": AgentAvailability.RoleDefault(model: "claude-opus-5-5", reasoningEffort: "xhigh"),
                "worker": AgentAvailability.RoleDefault(model: "claude-haiku-5-5", reasoningEffort: "high"),
            ],
            "codex": ["master": AgentAvailability.RoleDefault(model: "gpt-6-sol", reasoningEffort: "high")],
            "pi": ["master": AgentAvailability.RoleDefault(model: "local-model", reasoningEffort: "high")],
        ]
        configuration = AgentAvailability(agents: RoleDefaultsSettingsModel.defaultAgents.map { agent in
            AgentAvailability.Entry(name: agent, enabled: agent != disabledAgent, defaults: defaults[agent] ?? [:])
        })
    }

    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        switch request.method {
        case "agent_availability":
            let agents = configuration.agents.map { entry in
                [
                    "name": entry.name,
                    "enabled": entry.enabled,
                    "defaults": entry.defaults.mapValues { ["model": $0.model, "reasoning_effort": $0.reasoningEffort] },
                ] as [String: Any]
            }
            completion(.success(ServeMutationAck(data: ["agents": agents])))
        case "agent_availability.set":
            completion(.success(ServeMutationAck(data: [
                "agent": request.data["agent"] ?? "",
                "enabled": request.data["enabled"] == "true",
            ])))
        default:
            completion(.success(ServeMutationAck(data: nil)))
        }
    }
}

/// The instructions pages' backend: it answers reads with invented text and rev, and a write with a new rev.
/// `masterChangedOnDisk` and `projectChangedOnDisk` change a file the way another writer would.
private final class InstructionsPreviewClient: ServeMutationSending {
    static let masterText = "Prefer small, reviewable changes.\nAsk the master before choosing a design.\n"
    static let projectText = "This project builds with Go and SwiftUI.\nRun the linters before opening a PR.\n"
    private static let workerDefault = "Work only the assigned task.\nReport the result and the checks you ran.\n"

    private var master = (text: InstructionsPreviewClient.masterText, rev: "m1")
    private var project = (text: InstructionsPreviewClient.projectText, rev: "p1")
    private let fallback = SettingsPreviewMutationClient()

    func masterChangedOnDisk() {
        master = (text: "Prefer small, reviewable changes.\nAsk the master before choosing a design.\nKeep commits focused.\n", rev: "m2")
    }

    func projectChangedOnDisk() {
        project = (text: "This project builds with Go and SwiftUI.\nRun the linters and the tests before opening a PR.\n", rev: "p2")
    }

    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        guard request.method == "instructions.read" else {
            fallback.send(request, completion: completion)
            return
        }
        let audience = request.data["audience"] ?? ""
        var text = ""
        var rev = ""
        var isDefault = false
        switch (audience, request.data["project_id"]) {
        case ("master", nil):
            (text, rev) = master
        case ("worker", nil):
            text = Self.workerDefault
            isDefault = true
        case ("shared", .some):
            (text, rev) = project
        default:
            break
        }
        completion(.success(ServeMutationAck(data: [
            "audience": audience, "text": text, "exists": !rev.isEmpty, "default": isDefault,
            "rev": rev, "bytes": text.utf8.count, "limit_bytes": 8192,
        ])))
    }
}

private final class NewSessionPreviewMutationClient: ServeMutationSending {
    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        guard request.method == "agent_availability" else {
            completion(.success(ServeMutationAck(data: ["session_id": "qm-preview"])))
            return
        }
        let agents: [[String: Any]] = NewSessionFormModel.defaultAgents.map { name in
            ["name": name, "enabled": true, "defaults": [String: Any]()]
        }
        completion(.success(ServeMutationAck(data: ["agents": agents])))
    }
}

private final class SettingsPreviewModelClient: ServeModelSuggesting {
    func suggestModels(
        agent: String,
        role: String,
        refresh: Bool,
        completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void
    ) {
        // settings-models.svg's values: Opus for the master, Haiku for the worker.
        let model = role == "worker" ? "claude-haiku-5-5" : "claude-opus-5-5"
        completion(.success(ModelSuggestionResponse(
            models: [SessionModelOption(modelID: model)],
            defaultModel: model
        )))
    }
}

/// A backend that never answers: the pickers stay on their skeletons.
private final class SettingsPreviewStalledClient: ServeModelSuggesting, ServeReasoningEffortSuggesting {
    func suggestModels(agent: String, role: String, refresh: Bool, completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void) {}

    func suggestReasoningEfforts(agent: String, role: String, model: String, completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void) {}
}

private final class SettingsPreviewEffortClient: ServeReasoningEffortSuggesting {
    func suggestReasoningEfforts(
        agent: String,
        role: String,
        model: String,
        completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void
    ) {
        completion(.success(ReasoningEffortSuggestionResponse(
            efforts: ["low", "medium", "high", "xhigh"],
            defaultEffort: role == "worker" ? "high" : "xhigh"
        )))
    }
}

/// The selected-session panel over a model its content can change in, for the fade's recording.
@MainActor
final class SelectedSessionPanelFadeModel: ObservableObject {
    @Published var content: SelectedSessionPanelContent

    init(_ content: SelectedSessionPanelContent) {
        self.content = content
    }
}

struct SelectedSessionPanelFadeHarness: View {
    @ObservedObject var model: SelectedSessionPanelFadeModel

    var body: some View {
        SelectedSessionPanel(content: model.content, onCopyID: { _ in })
    }
}
#endif
