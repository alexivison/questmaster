import Foundation
import QuestmasterCore

/// The Battle Report's View menu (decided 2026-12-21): a tick row for each kind of content a card draws (`DashboardCardContent`), pull requests and artifacts. A kind that is
/// not ticked lays the card out as if the group had none; the choice is kept across launches; the menu is the Action filter's in its keys and its closing, and only
/// one of the two is open at a time.
struct DashboardCardContentTests {
    static func run() {
        theKindsAreOneEnumWithALabelAndAnIcon()
        bothShownIsTheLayoutThatWasThere()
        hiddenPullRequestsLayOutAsIfThereWereNone()
        hiddenArtifactsLayOutAsIfThereWereNone()
        bothHiddenLeavesTheMasterAndItsWorkersAndNoRoom()
        theChipsGoWithThePullRequestLines()
        theHeightSignatureFollowsWhatIsDrawn()
        thePreferenceKeepsWhatWasHiddenAndDefaultsToShown()
        theStoreTicksAndSaves()
        theMenuOpensAndClosesLikeTheActionFilter()
        theMenuTakesTheFilterDropdownsKeys()
        print("DashboardCardContentTests: all tests passed")
    }

    private static func columns(_ workers: Int, _ pulls: Int, _ artifacts: Int, shown: Bool = true, content: Set<DashboardCardContent>) -> DashboardGroupColumns {
        DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: shown, shown: content)
    }

    private static let all = DashboardCardContent.all
    private static let noPullRequests: Set<DashboardCardContent> = [.artifacts]
    private static let noArtifacts: Set<DashboardCardContent> = [.pullRequests]
    private static let neither: Set<DashboardCardContent> = []

    private static func theKindsAreOneEnumWithALabelAndAnIcon() {
        expect(DashboardCardContent.allCases == [.pullRequests, .artifacts] && all == Set(DashboardCardContent.allCases), "the menu's rows are the cases, pull requests first, all shown by default")
        expect(DashboardCardContent.allCases.map(\.title) == ["Pull requests", "Artifacts"], "each has its label")
        let icons = DashboardCardContent.allCases.map(\.iconName)
        expect(icons == ["watcher-eye", "artifacts-bedroll-pack"] && Set(icons).count == icons.count, "and its own icon: the Watcher's eye and the Artifacts button's pack")
    }

    private static func bothShownIsTheLayoutThatWasThere() {
        for (workers, pulls, artifacts) in [(0, 0, 0), (0, 2, 0), (0, 5, 5), (0, 0, 9), (1, 0, 0), (2, 3, 0), (4, 5, 9)] {
            let old = DashboardGroupColumns(workerCount: workers, pullRequestCount: pulls, artifactCount: artifacts, columnShown: true)
            expect(old == columns(workers, pulls, artifacts, content: all), "showing every kind changes nothing for \(workers) workers, \(pulls) pull requests, \(artifacts) artifacts")
        }
    }

    /// With the pull request lines off the card is the group with no pull requests: DashboardGroupColumns picks the layout.
    private static func hiddenPullRequestsLayOutAsIfThereWereNone() {
        for (workers, artifacts) in [(0, 0), (0, 3), (0, 9), (2, 0), (2, 5)] {
            let hidden = columns(workers, 7, artifacts, content: noPullRequests)
            let none = columns(workers, 0, artifacts, content: all)
            expect(hidden.left == none.left && hidden.rightPullRequests == none.rightPullRequests && hidden.rightArtifacts == none.rightArtifacts, "no pull request lines: \(workers) workers, \(artifacts) artifacts lay out as with no pull requests")
            expect(hidden.artifactLayout == none.artifactLayout && hidden.artifactCells == none.artifactCells && hidden.hiddenArtifacts == none.hiddenArtifacts && hidden.artifactGridColumns == none.artifactGridColumns, "and the artifacts take the room the pull requests left (\(workers), \(artifacts))")
            expect(hidden.hasRight == none.hasRight && hidden.hasLower == none.hasLower && hidden.reservesColumnRoom == none.reservesColumnRoom, "and so does the card's room (\(workers), \(artifacts))")
        }
        let grid = columns(0, 7, 9, content: noPullRequests)
        expect(grid.artifactGridColumns == 4 && grid.artifactCells == 8 && grid.hiddenArtifacts == 2, "no workers: the artifacts' grid is four wide, 7 and a +2, with no pull request column beside it")
        expect(columns(0, 7, 0, content: noPullRequests).left == .nothing, "no workers, no artifacts: the pull requests take no left column, the card is the master's row alone")
    }

    private static func hiddenArtifactsLayOutAsIfThereWereNone() {
        for (workers, pulls) in [(0, 0), (0, 3), (2, 0), (2, 4)] {
            let hidden = columns(workers, pulls, 9, content: noArtifacts)
            let none = columns(workers, pulls, 0, content: all)
            expect(hidden.left == none.left && hidden.rightPullRequests == none.rightPullRequests && !hidden.rightArtifacts, "no artifact lines: \(workers) workers, \(pulls) pull requests lay out as with no artifacts")
            expect(hidden.artifactLayout == nil && hidden.artifactCells == 0 && hidden.shownArtifacts == 0 && hidden.hiddenArtifacts == 0 && hidden.artifactGridColumns == 0, "no grid, no column lines, no +N (\(workers), \(pulls))")
            expect(hidden.hasRight == none.hasRight && hidden.hasLower == none.hasLower && hidden.reservesColumnRoom == none.reservesColumnRoom, "and the same room (\(workers), \(pulls))")
        }
        expect(columns(0, 3, 9, content: noArtifacts).left == .pullRequests, "no workers: the pull requests take the left column in their grid, as with no artifacts")
    }

    /// Neither kind: the master's row and its workers, whose text takes the card's width, with no room kept for a column.
    private static func bothHiddenLeavesTheMasterAndItsWorkersAndNoRoom() {
        let workers = columns(3, 4, 9, content: neither)
        expect(workers.left == .workers && !workers.hasRight && !workers.hasColumnRoom && !workers.reservesColumnRoom, "workers stay, with no column and no room kept: their text no longer narrows")
        expect(columns(3, 0, 0, content: all).reservesColumnRoom, "a group with nothing for the column keeps its room while a kind is shown, so the cards' bars line up")
        expect(columns(3, 0, 0, content: noPullRequests).reservesColumnRoom && columns(3, 0, 0, content: noArtifacts).reservesColumnRoom, "and with one switch on")
        let alone = columns(0, 4, 9, content: neither)
        expect(alone.left == .nothing && !alone.hasLower && !alone.hasRight, "no workers: the card is the master's row alone")
        expect(!columns(0, 4, 9, shown: false, content: neither).hasLower, "a narrow list too")
    }

    private static func theChipsGoWithThePullRequestLines() {
        typealias C = DashboardGroupColumns
        expect(C.showsPullRequestChips(columnShown: false, shown: all), "a narrow list counts its pull requests as chips")
        expect(!C.showsPullRequestChips(columnShown: true, shown: all), "a wide list has the lines instead")
        expect(!C.showsPullRequestChips(columnShown: false, shown: noPullRequests) && !C.showsPullRequestChips(columnShown: false, shown: neither), "with the pull request lines off the chips are hidden too")
        expect(C.showsPullRequestChips(columnShown: false, shown: noArtifacts), "the artifact switch leaves them")
        expect(columns(2, 3, 3, shown: false, content: noPullRequests).showsPullRequestChips == false && columns(2, 3, 3, shown: false, content: all).showsPullRequestChips, "the layout answers the same")
    }

    private static func theHeightSignatureFollowsWhatIsDrawn() {
        let artifacts = (1...3).map { ArtifactReference(kind: "markdown", path: "/tmp/a\($0).md", label: "a\($0)", sessionID: "m1", projectID: "p1", addedAt: "2026-12-1\($0)T09:00:00Z") }
        let master = TrackerSession(id: "m1", title: "m1", repoName: "A", agent: "claude", role: "master", state: "working", artifacts: artifacts)
        let worker = TrackerSession(id: "m1-a", title: "w", repoName: "A", agent: "claude", role: "worker", state: "working", parentID: "m1")
        let page = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: [pullRequest()], workerLines: [:])
        let base = page.heightSignature(shown: all)
        expect(base == page.heightSignature(), "the default is both shown")
        expect(base[0].pullRequests == 1 && base[0].artifacts == 3, "both shown: one pull request line and three artifact cells, got \(base[0].pullRequests), \(base[0].artifacts)")
        let noPulls = page.heightSignature(shown: noPullRequests)
        expect(noPulls[0].pullRequests == 0 && noPulls[0].artifacts == 3, "pull requests off: they count none")
        let noArts = page.heightSignature(shown: noArtifacts)
        expect(noArts[0].pullRequests == 1 && noArts[0].artifacts == 0, "artifacts off: the cells count none")
        expect(base != noPulls && base != noArts && noPulls != noArts && base != page.heightSignature(shown: neither), "each switch changes the signature")
        expect(DashboardHeightMotion.animates(from: base, to: noPulls) && DashboardHeightMotion.animates(from: noPulls, to: base), "so a toggle animates the card's height, both ways")
        let bare = DashboardModel.build(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, worker])], pullRequests: [], workerLines: [:])
        expect(bare.heightSignature(shown: noArtifacts)[0].artifacts == 0 && bare.heightSignature(shown: noArtifacts)[0].pullRequests == 0, "a card with nothing to hide keeps its signature")
        // Rows' text and the groups' own lists do not change with the switches: the pane lists every pull request and artifact whatever they say.
        expect(page.groups[0].allPullRequests.count == 1 && page.groups[0].artifacts.count == 3, "the group's own lists, which the pane reads, are whole")
    }

    private static func pullRequest() -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#1", "host": "github.com", "owner": "owner", "repo": "repo", "number": 1,
            "watchers": [["session_id": "m1", "added_at": "2026-12-01T10:00:00Z"]],
            "status": [
                "state": "open", "draft": false, "conflicts": false, "additions": 1, "deletions": 2, "stale": false, "title": "PR",
                "updated_at": "2026-12-01T00:00:00Z", "review": "none", "ci": "success",
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object), let row = try? JSONDecoder().decode(PullRequestRow.self, from: data) else {
            fail("the pull request fixture should decode")
        }
        return row
    }

    private static func thePreferenceKeepsWhatWasHiddenAndDefaultsToShown() {
        let suite = "questmaster.dashboard-card-content-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fail("test preferences should be available")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(DashboardCardContentPreference.load(in: defaults) == all, "every kind is shown until the user hides one")
        for shown in [noPullRequests, noArtifacts, neither, all] {
            DashboardCardContentPreference.save(shown, in: defaults)
            expect(DashboardCardContentPreference.load(in: defaults) == shown, "\(shown.map(\.rawValue).sorted()) is kept")
        }
        // What is kept is what was hidden, so a kind added later shows, and a name no kind has any more is dropped.
        defaults.set(["artifacts", "gone"], forKey: DashboardCardContentPreference.hiddenKey)
        expect(DashboardCardContentPreference.load(in: defaults) == noArtifacts, "an unknown kept name is ignored")
        DashboardCardContentPreference.save(noPullRequests, in: defaults)
        expect(defaults.stringArray(forKey: DashboardCardContentPreference.hiddenKey) == ["pullRequests"], "the kept value is the hidden kinds")
    }

    private static func theStoreTicksAndSaves() {
        var saved: [Set<DashboardCardContent>] = []
        let store = DashboardStore(cardContent: noArtifacts, saveCardContent: { saved.append($0) })
        expect(store.cardContent == noArtifacts, "the store starts from the kept choice")
        store.toggleCardContent(at: 0)
        expect(store.cardContent == neither && saved == [neither], "ticking the first row (Pull requests) hides it and saves")
        expect(store.viewMenu.cursor == 0, "the cursor is on the row ticked")
        store.toggleCardContent(at: 1)
        expect(store.cardContent == noPullRequests && saved.last == noPullRequests && store.viewMenu.cursor == 1, "the second row shows Artifacts again, leaving the other")
        store.toggleCardContent(at: 0)
        expect(store.cardContent == all && saved.count == 3, "and both come back")
        store.toggleCardContent(at: 2)
        store.toggleCardContent(at: -1)
        expect(store.cardContent == all && saved.count == 3 && store.viewMenu.cursor == 0, "a row that is not there changes nothing")
        expect(DashboardStore().cardContent == all, "a store with no kept choice shows every kind")
    }

    private static func key(_ character: String?, keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: [])
    }

    private static func store() -> DashboardStore {
        let store = DashboardStore()
        let master = TrackerSession(id: "m", title: "m", repoName: "A", agent: "claude", role: "master", state: "working")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [master])], isVisible: true)
        return store
    }

    /// Opening one closes the other; a tap outside, leaving the page and Esc close it, and Esc closes before it leaves.
    private static func theMenuOpensAndClosesLikeTheActionFilter() {
        let store = store()
        store.toggleViewMenu()
        expect(store.viewMenu.isOpen && !store.filterMenu.isOpen, "the View button opens its menu, cursor on the first row")
        store.toggleFilterMenu()
        expect(store.filterMenu.isOpen && !store.viewMenu.isOpen, "the funnel opens the Action menu and closes this one")
        store.toggleViewMenu()
        expect(store.viewMenu.isOpen && !store.filterMenu.isOpen, "and the View button the other way round: one menu at a time")
        store.toggleViewMenu()
        expect(!store.viewMenu.isOpen, "the button closes it again")
        store.toggleViewMenu()
        store.closeViewMenu()
        expect(!store.viewMenu.isOpen, "a click elsewhere closes it (`closeViewMenu`)")
        store.toggleViewMenu()
        _ = store.sync(repos: [], isVisible: false)
        expect(!store.viewMenu.isOpen, "leaving the page closes it")
        let again = self.store()
        again.toggleViewMenu()
        expect(again.handle(key(nil, keyCode: 53)) == .none && !again.viewMenu.isOpen, "Esc closes an open View menu first")
        expect(again.handle(key(nil, keyCode: 53)) == .leave, "and leaves the page once it is closed")
        again.toggleViewMenu()
        again.toggleViewMenu()
        again.toggleViewMenu()
        again.toggleViewMenu()
        expect(!again.viewMenu.isOpen, "toggling twice twice is closed")
    }

    /// The open menu takes the filter dropdown's keys: j and k (and the arrows) move, Return and Space tick, and none reaches the list. `f` is the Action menu's.
    private static func theMenuTakesTheFilterDropdownsKeys() {
        var saved = 0
        let store = DashboardStore(saveCardContent: { _ in saved += 1 })
        let master = TrackerSession(id: "m", title: "m", repoName: "A", agent: "claude", role: "master", state: "working")
        let second = TrackerSession(id: "n", title: "n", repoName: "A", agent: "claude", role: "master", state: "working")
        _ = store.sync(repos: [TrackerRepo(id: "r", name: "A", sessions: [master, second])], isVisible: true)
        store.toggleViewMenu()
        expect(store.handle(key("j")) == .none && store.viewMenu.cursor == 1, "j moves the open menu's cursor")
        expect(store.navigator.cursorID == "m", "and not the list's")
        expect(store.handle(key("j")) == .none && store.viewMenu.cursor == DashboardCardContent.allCases.count - 1, "it stops at the last row")
        expect(store.handle(key("k")) == .none && store.viewMenu.cursor == 0, "k moves it back")
        expect(store.handle(key(nil, keyCode: 36)) == .none && store.cardContent == noPullRequests && saved == 1, "Return ticks the row under the cursor (Pull requests), and saves")
        expect(store.handle(key(" ")) == .none && store.cardContent == all && saved == 2, "Space ticks it again")
        expect(store.viewMenu.isOpen, "ticking leaves the menu open")
        expect(store.handle(key("f")) == .none && store.filterMenu.isOpen && !store.viewMenu.isOpen, "f is the Action menu's key: it opens that one and closes this")
        expect(store.handle(key("f")) == .none && !store.filterMenu.isOpen, "and closes it again")
        expect(store.handle(key("j")) == .none && store.navigator.cursorID == "n", "with both closed, j moves the list again")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("DashboardCardContentTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
