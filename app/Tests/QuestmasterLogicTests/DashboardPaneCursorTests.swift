import Foundation
import QuestmasterCore

/// The detail pane's keyboard cursor (`DashboardPaneStops`, `DashboardNavigator.paneCursor`): its stops from a real pane, j/k and `gg`/`G`, Return on each
/// kind of stop, the Log's page keys from any stop, the reset when the pane shows another session, and the width an open artifact gives the right column.
struct DashboardPaneCursorTests {
    static func run() {
        theStopsRunTopToBottomAsThePaneDrawsThem()
        aPaneWithNothingListedHasTheFieldOnly()
        jAndKWalkTheStopsAndWrapLikeTheList()
        ggAndGJumpToTheFirstAndLastStop()
        theCursorAsksThePaneToScrollItsStopIntoView()
        returnActsOnEachKindOfStop()
        oYAndShiftYActOnThePullRequestAndArtifactStops()
        oYAndShiftYNeedThePaneAndItsCursorOnAnItem()
        theLogTakesThePageKeysWhereverTheCursorIs()
        theListScrollsTheLogWithThePageKeys()
        aAndPPutTheKeysOnTheShownSessionsSections()
        aAndPDoNothingWithoutStopsOrAPane()
        escReturnsTheKeysFromThePaneToTheListAndShiftCommandLDoesNotEnterIt()
        theCursorGoesToTheFirstStopForAnotherSession()
        theCursorKeepsItsStopOrItsPlaceThroughARebuild()
        theFieldIsTheCursorWhenTheKeysCameFromThePane()
        theCursorLookIsTheListsOutlineAndHidesWithTheKeys()
        anOpenArtifactWidensTheColumnToAShareOfThePage()
        theWidthMotionKeepsTheLargerRoomWhileItRuns()
    }

    private static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private static func key(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
        Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
    }

    private static let enter = key(nil, keyCode: 36)

    private static func pr(_ number: Int, session: String) -> PullRequestRow {
        let object: [String: Any] = [
            "key": "github.com/owner/repo#\(number)", "host": "github.com", "owner": "owner", "repo": "repo", "number": number,
            "watchers": [["session_id": session, "added_at": "2026-12-01T10:00:00Z"]],
            "status": [
                "state": "open", "draft": false, "additions": 1, "deletions": 2, "stale": false, "title": "PR \(number)",
                "updated_at": "2026-12-01T00:00:00Z", "review": "none", "ci": "none",
            ] as [String: Any],
        ]
        return try! JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func artifact(_ id: String, _ day: Int) -> ArtifactReference {
        let stamp = String(format: "2026-12-%02dT10:00:00Z", day)
        return ArtifactReference(kind: "html", path: "/tmp/\(id).html", label: id, sessionID: "m", projectID: "p", addedAt: stamp, id: id, sessionIDs: ["m"])
    }

    /// A page of one master with a worker; the master holds `artifacts` artifacts and two pull requests (one its own, one its worker's).
    private static func store(artifacts: Int, pulls: Bool = true) -> DashboardStore {
        let store = DashboardStore(calendar: tokyo)
        let list = (0..<artifacts).map { artifact("a\($0)", $0 + 1) }
        var master = TrackerSession(id: "m", title: "m", repoName: "A", agent: "claude", role: "master", artifacts: list)
        master.pullRequestsRev = "r1"
        let worker = TrackerSession(id: "w1", title: "w1", repoName: "A", agent: "codex", role: "worker", state: "working", parentID: "m")
        let requests = store.sync(repos: [TrackerRepo(id: "a", name: "A", sessions: [master, worker])], isVisible: true)
        if pulls, let request = requests.pullRequests.first {
            _ = store.apply([pr(1, session: "m"), pr(2, session: "w1")], for: request)
            store.flushPendingRebuild()
        }
        return store
    }

    private static func toPane(_ store: DashboardStore) {
        store.navigator.focus(.detail)
    }

    private static func theStopsRunTopToBottomAsThePaneDrawsThem() {
        let ten = store(artifacts: 7)
        let stops = ten.pane.map(DashboardPaneStops.make(pane:))?.stops ?? []
        // Seven artifacts: the section draws the newest five, with a +N in its header.
        let expected: [DashboardPaneStop] = [
            .pullRequest("github.com/owner/repo#1"), .pullRequest("github.com/owner/repo#2"), .moreArtifacts,
            .artifact("a6"), .artifact("a5"), .artifact("a4"), .artifact("a3"), .artifact("a2"), .compose,
        ]
        expect(stops == expected, "pull requests, the +N, the five artifact rows, the field (the Log is no stop): got \(stops)")
        let five = store(artifacts: 5).pane.map(DashboardPaneStops.make(pane:))?.stops ?? []
        expect(!five.contains(.moreArtifacts) && five.count == 2 + 5 + 1, "five artifacts have no +N, got \(five)")
        expect(ten.pane.map(DashboardPaneStops.make(pane:))?.urls["github.com/owner/repo#1"]?.absoluteString == "https://github.com/owner/repo/pull/1", "a pull request's stop knows its page")
    }

    private static func aPaneWithNothingListedHasTheFieldOnly() {
        let bare = store(artifacts: 0, pulls: false)
        expect(bare.pane.map(DashboardPaneStops.make(pane:))?.stops == [.compose], "no pull requests and no artifacts: the field alone, the Log is no stop")
        expect(bare.navigator.paneCursor == .compose, "the cursor starts on the first stop, the field")
    }

    private static func jAndKWalkTheStopsAndWrapLikeTheList() {
        let s = store(artifacts: 7)
        let nav = s.navigator
        toPane(s)
        expect(nav.area == .detail && nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "the cursor opens on the first pull request, got \(String(describing: nav.paneCursor)) in \(nav.area)")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#2") && nav.paneScroll == nil, "j moves to the next stop and no longer scrolls by lines")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .moreArtifacts, "past the last pull request is the +N in the Artifacts header")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .artifact("a6"), "then the first artifact row")
        _ = nav.handle(key("k"))
        expect(nav.paneCursor == .moreArtifacts, "k steps back")
        for _ in 0..<6 { _ = nav.handle(key("j")) }
        expect(nav.paneCursor == .compose, "the field is the last stop")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "j wraps from the field to the first stop")
        _ = nav.handle(key("k"))
        expect(nav.paneCursor == .compose, "and k from the first to the last")
        expect(nav.cursorID == "m" && nav.shownID == "m", "the list's cursor and the shown session do not move")
        _ = nav.handle(key(nil, keyCode: 125))
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "the arrows are j and k")
    }

    private static func ggAndGJumpToTheFirstAndLastStop() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        toPane(s)
        _ = nav.handle(key("G"))
        expect(nav.paneCursor == .compose, "G goes to the last stop")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "gg to the first")
    }

    private static func theCursorAsksThePaneToScrollItsStopIntoView() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        toPane(s)
        _ = nav.handle(key("j"))
        expect(nav.paneReveal?.stop == .pullRequest("github.com/owner/repo#2"), "a move asks the pane to bring the stop into view")
        let serial = nav.paneReveal?.serial
        _ = nav.handle(key("j"))
        expect(nav.paneReveal?.stop == .artifact("a1") && nav.paneReveal?.serial != serial, "each move is its own request")
        _ = nav.handle(key("G"))
        expect(nav.paneReveal?.stop == .artifact("a1"), "the message field stands under the scroll area and asks for no scroll")
        _ = nav.handle(key("g"))
        _ = nav.handle(key("g"))
        expect(nav.paneScroll?.step == .top, "the first stop scrolls to the top, so its section header shows")
    }

    private static func returnActsOnEachKindOfStop() {
        let s = store(artifacts: 7)
        let nav = s.navigator
        toPane(s)
        expect(nav.handle(enter) == .openPullRequest(URL(string: "https://github.com/owner/repo/pull/1")!), "Return on a pull request opens its page, as a click does")
        _ = nav.handle(key("j"))
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .moreArtifacts && nav.handle(enter) == .none, "Return on the +N takes no App action")
        expect(nav.column.showsArtifacts && nav.column.route == .list && nav.area == .detail, "it opens the Artifacts panel on its list, as a click does")
        nav.toggleArtifacts()
        expect(nav.column.showsDetail, "back on the pane")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .artifact("a6") && nav.handle(enter) == .none, "Return on an artifact row")
        expect(nav.column.viewerArtifactID == "a6", "opens it in the Artifacts panel's viewer, as a click does")
        _ = nav.stepBackColumn()
        _ = nav.stepBackColumn()
        expect(nav.column.showsDetail, "stepping back returns to the pane")
        _ = nav.handle(key("j"))
        _ = nav.handle(key("G"))
        expect(nav.paneCursor == .compose, "G")
        expect(nav.handle(enter) == .focusCompose && nav.area == .compose, "Return on the field puts the keys in it, as `i` does")
        expect(nav.composeKey(key(nil, keyCode: 53)) == .leave && nav.area == .detail && nav.paneCursor == .compose, "Esc returns the keys to the pane, the cursor on the field")
        nav.leaveCompose()
        _ = nav.handle(key("k"))
        expect(nav.paneCursor == .artifact("a2"), "k from the field lands on the last artifact: no stop for the Log between them")
    }

    private static func oYAndShiftYActOnThePullRequestAndArtifactStops() {
        let s = store(artifacts: 7)
        let nav = s.navigator
        toPane(s)
        let page = URL(string: "https://github.com/owner/repo/pull/1")!
        let y = key("y", keyCode: 16)
        let shiftY = key("Y", [.shift], keyCode: 16)
        let o = key("o", keyCode: 31)
        // A pull request stop: the Watcher's keys. `d` (the Watcher's diff) is no pane key.
        expect(nav.handle(o) == .openPullRequest(page), "o on a pull request opens its page")
        expect(nav.handle(y) == .copyPullRequest("github.com/owner/repo#1"), "y copies its ID, host/owner/repo#number")
        expect(nav.handle(shiftY) == .copyPullRequest(page.absoluteString), "Y copies its URL")
        expect(nav.handle(key("d", keyCode: 2)) == .none && nav.handle(key("D", [.shift], keyCode: 2)) == .none, "d does nothing on the pane")
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "the keys move no cursor")
        // The artifact rows: the Artifacts panel list's keys, whose actions the App already runs.
        _ = nav.handle(key("j"))
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .moreArtifacts, "on the +N")
        expect(nav.handle(o) == .none && nav.handle(y) == .none && nav.handle(shiftY) == .none, "the +N takes none of the three")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .artifact("a6"), "on an artifact row")
        expect(nav.handle(o) == .artifactAction(.openExternal, "a6"), "o opens it in its external app")
        expect(nav.handle(y) == .artifactAction(.copyID, "a6"), "y copies its ID")
        expect(nav.handle(shiftY) == .artifactAction(.copyPath, "a6"), "Y copies its path")
        expect(nav.paneCursor == .artifact("a6") && nav.column.showsDetail, "the pane keeps the keys and its cursor")
        _ = nav.handle(key("G"))
        expect(nav.paneCursor == .compose, "G")
        expect(nav.handle(o) == .none && nav.handle(y) == .none && nav.handle(shiftY) == .none, "the message field takes none of the three")
    }

    private static func oYAndShiftYNeedThePaneAndItsCursorOnAnItem() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        // On the sessions list y is the session ID and d deletes: the pane's keys are not the list's.
        expect(nav.area == .sessions, "the list has the keys")
        expect(nav.handle(key("y", keyCode: 16)) == .sessionAction(.copyID, "m"), "y on the list copies the session's ID")
        expect(nav.handle(key("d", keyCode: 2)) == .sessionAction(.delete, "m"), "d on the list is still delete")
        expect(nav.handle(key("o", keyCode: 31)) == .none && nav.handle(key("Y", [.shift], keyCode: 16)) == .none, "o and Y do nothing on the list")
        // In the Artifacts panel the keys are the panel's (its own cursor), not the pane's stop.
        toPane(s)
        nav.toggleArtifacts()
        expect(nav.column.showsArtifacts, "the panel shows")
        let acted = nav.handle(key("y", keyCode: 16))
        if case .artifactAction(.copyID, _) = acted {} else { expect(false, "y in the Artifacts panel stays the panel's artifact action, got \(acted)") }
        // A pull request with no page copies its ID and opens nothing.
        let bare = DashboardNavigator()
        bare.update(paneStops: DashboardPaneStops(stops: [.pullRequest("k#1"), .compose], urls: [:]), for: "m")
        bare.focus(.detail)
        expect(bare.paneCursor == .pullRequest("k#1"), "a pull request stop with no page")
        expect(bare.handle(key("o", keyCode: 31)) == .none && bare.handle(key("Y", [.shift], keyCode: 16)) == .none, "o and Y have nothing to act on")
        expect(bare.handle(key("y", keyCode: 16)) == .copyPullRequest("k#1"), "y still copies the ID")
    }

    private static func theLogTakesThePageKeysWhereverTheCursorIs() {
        let s = store(artifacts: 0, pulls: false)
        let nav = s.navigator
        toPane(s)
        expect(nav.paneCursor == .compose, "the field is the only stop here")
        _ = nav.handle(key("f", [.control]))
        expect(nav.logScroll?.step == .pages(1) && nav.paneScroll == nil, "Ctrl-F pages the Log, not the pane")
        _ = nav.handle(key("u", [.control]))
        expect(nav.logScroll?.step == .pages(-0.5), "Ctrl-U half a page up")
        _ = nav.handle(key("d", [.control]))
        expect(nav.logScroll?.step == .pages(0.5), "Ctrl-D half a page down")
        let withStops = store(artifacts: 2)
        toPane(withStops)
        let onRow = withStops.navigator
        expect(onRow.paneCursor == .pullRequest("github.com/owner/repo#1"), "the cursor is on a pull request")
        _ = onRow.handle(key("d", [.control]))
        expect(onRow.logScroll?.step == .pages(0.5) && onRow.paneScroll == nil, "Ctrl-D scrolls the Log from a pull request too")
        _ = onRow.handle(key("G"))
        _ = onRow.handle(key("b", [.control]))
        expect(onRow.paneCursor == .compose && onRow.logScroll?.step == .pages(-1), "and from the message field")
    }

    /// Decided 2026-12-16 (qst-1797393295): Ctrl-D/U and Ctrl-F/B scroll the pane's Log while the list has the keys; `d` alone stays delete.
    private static func theListScrollsTheLogWithThePageKeys() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        expect(nav.area == .sessions, "the list has the keys")
        let moved = nav.paneCursor
        expect(nav.handle(key("d", [.control])) == .none && nav.logScroll?.step == .pages(0.5) && nav.area == .sessions, "Ctrl-D scrolls the Log half a page down from the list")
        _ = nav.handle(key("u", [.control]))
        expect(nav.logScroll?.step == .pages(-0.5), "Ctrl-U half a page up")
        _ = nav.handle(key("f", [.control]))
        expect(nav.logScroll?.step == .pages(1), "Ctrl-F a page down")
        _ = nav.handle(key("b", [.control]))
        expect(nav.logScroll?.step == .pages(-1), "Ctrl-B a page up")
        expect(nav.paneScroll == nil && nav.paneCursor == moved && nav.cursorID == "m" && nav.area == .sessions, "the list's cursor, the pane's cursor and the pane's own scroll are untouched")
        expect(nav.handle(key("d")) == .sessionAction(.delete, "m"), "`d` alone still deletes")
        let before = nav.logScroll
        nav.focus(.sidebar)
        _ = nav.handle(key("d", [.control]))
        expect(nav.logScroll == before, "the sidebar is not asked: the list's keys only")
    }

    /// Decided 2026-12-16: `a` and `p` put the keys in the pane on the first stop of the shown session's Artifacts or Pull Requests section.
    private static func aAndPPutTheKeysOnTheShownSessionsSections() {
        let s = store(artifacts: 7)
        let nav = s.navigator
        expect(nav.area == .sessions && nav.shownID == "m", "the list has the keys, the pane shows the master")
        expect(nav.handle(key("a")) == .none && nav.area == .detail && nav.paneCursor == .moreArtifacts, "`a` from the list: the keys in the pane, on the Artifacts section's first stop (the +N when it has one)")
        expect(nav.paneReveal?.stop == .moreArtifacts, "and the pane scrolls it into view")
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .artifact("a6"), "j walks on from there")
        expect(nav.handle(key("p")) == .none && nav.area == .detail && nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "`p` in the pane jumps to the first Pull Requests row")
        expect(nav.handle(key("a")) == .none && nav.paneCursor == .moreArtifacts && nav.area == .detail, "and `a` in the pane back to the Artifacts section")
        nav.moveArea(.left)
        nav.moveMaster(.down)
        nav.select("w1")
        nav.moveMaster(.up)
        expect(nav.cursorID == "m" && nav.shownID == "w1", "the premise: the cursor is on the master, the pane shows the worker")
        expect(nav.handle(key("p")) == .none && nav.area == .detail && nav.paneCursor == .pullRequest("github.com/owner/repo#2") && nav.cursorID == "m" && nav.shownID == "w1", "`p` acts on the shown session (the worker's pull request), not the cursor's")
        nav.moveArea(.left)
        let five = store(artifacts: 5).navigator
        expect(five.handle(key("a")) == .none && five.paneCursor == .artifact("a4"), "with no +N the first stop is the first artifact row")
        // Letters with a modifier are not the page's keys.
        let modified = store(artifacts: 2).navigator
        _ = modified.handle(key("a", [.control]))
        _ = modified.handle(key("p", [.command]))
        expect(modified.area == .sessions, "⌃a and ⌘p do not move the keys")
        // Keys sit in the pane, so Return acts on the stop it landed on.
        let open = store(artifacts: 2)
        _ = open.navigator.handle(key("a"))
        expect(open.navigator.handle(enter) == .none && open.navigator.column.viewerArtifactID == "a1", "Return on the landed stop acts as on any stop")
    }

    private static func aAndPDoNothingWithoutStopsOrAPane() {
        let noArtifacts = store(artifacts: 0)
        let nav = noArtifacts.navigator
        expect(nav.handle(key("a")) == .none && nav.area == .sessions, "`a` with no artifacts does nothing: the keys stay on the list")
        expect(nav.handle(key("p")) == .none && nav.area == .detail && nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "`p` with pull requests puts them in the pane")
        let before = nav.paneCursor
        _ = nav.handle(key("a"))
        expect(nav.paneCursor == before && nav.area == .detail, "in the pane `a` with no artifacts moves nothing")
        let noPulls = store(artifacts: 2, pulls: false)
        expect(noPulls.navigator.handle(key("p")) == .none && noPulls.navigator.area == .sessions, "`p` with no pull requests does nothing")
        expect(noPulls.navigator.handle(key("a")) == .none && noPulls.navigator.area == .detail, "and `a` still works there")
        let artifactsPanel = store(artifacts: 2)
        artifactsPanel.navigator.toggleArtifacts()
        expect(artifactsPanel.navigator.handle(key("a")) == .none && artifactsPanel.navigator.area == .sessions, "the pane is not showing: `a` does nothing")
        artifactsPanel.navigator.toggleColumn()
        artifactsPanel.navigator.toggleColumn()
        artifactsPanel.navigator.toggleArtifacts()
        artifactsPanel.navigator.toggleColumn()
        expect(artifactsPanel.navigator.handle(key("p")) == .none && artifactsPanel.navigator.area == .sessions, "nor with the column closed")
        let empty = DashboardNavigator()
        expect(empty.handle(key("a")) == .none && empty.handle(key("p")) == .none && empty.area == .sessions, "a page with no rows has no pane")
    }

    /// Decided 2026-12-16: the pane takes the keys through `i`, `a` or `p` only; Esc in it goes back to the list, and the list's Esc leaves the page.
    private static func escReturnsTheKeysFromThePaneToTheListAndShiftCommandLDoesNotEnterIt() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        nav.moveArea(.right)
        expect(nav.area == .sessions, "⇧⌘L from the list does not enter the pane")
        _ = nav.handle(key("p"))
        expect(nav.area == .detail, "`p` does")
        nav.moveArea(.right)
        expect(nav.area == .detail, "⇧⌘L from the pane stays")
        let esc = key(nil, keyCode: 53)
        expect(nav.handle(esc) == .none && nav.area == .sessions && nav.cursorID == "m", "Esc in the pane returns the keys to the list, not out of the page")
        expect(nav.handle(esc) == .leave, "Esc on the list leaves the page")
        _ = nav.handle(key("a"))
        nav.moveArea(.left)
        expect(nav.area == .sessions, "⇧⌘H from the pane still returns to the list")
        _ = nav.handle(key("i"))
        expect(nav.area == .compose, "`i` is the third way in")
        expect(nav.composeKey(esc) == .leave && nav.area == .sessions, "and Esc in the field goes back to where it came from")
    }

    private static func theCursorGoesToTheFirstStopForAnotherSession() {
        let s = store(artifacts: 2)
        let nav = s.navigator
        toPane(s)
        _ = nav.handle(key("G"))
        _ = nav.handle(key("k"))
        expect(nav.paneCursor == .artifact("a0"), "the cursor is on the last artifact")
        nav.select("w1")
        expect(s.pane?.entry.id == "w1" && nav.paneCursor == .pullRequest("github.com/owner/repo#2"), "another session's pane starts on its first stop")
        nav.select("m")
        expect(nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "and so does going back")
    }

    private static func theCursorKeepsItsStopOrItsPlaceThroughARebuild() {
        let nav = DashboardNavigator()
        func stops(_ list: [DashboardPaneStop]) -> DashboardPaneStops { DashboardPaneStops(stops: list, urls: [:]) }
        nav.update(rows: [DashboardNavRow(id: "m", isMaster: true, groupID: "m")], attachedSessionID: nil)
        nav.open(attachedSessionID: nil)
        nav.update(paneStops: stops([.artifact("a"), .artifact("b"), .artifact("c"), .compose]), for: "m")
        nav.focus(.detail)
        _ = nav.handle(key("j"))
        _ = nav.handle(key("j"))
        expect(nav.paneCursor == .artifact("c"), "on the third")
        nav.update(paneStops: stops([.artifact("x"), .artifact("c"), .compose]), for: "m")
        expect(nav.paneCursor == .artifact("c"), "the same session, the stop still listed: the cursor stays on it")
        nav.update(paneStops: stops([.artifact("x"), .artifact("y"), .compose]), for: "m")
        expect(nav.paneCursor == .artifact("y"), "the stop left: it keeps its place in the walk, the one now there")
        nav.update(paneStops: stops([.compose]), for: "m")
        expect(nav.paneCursor == .compose, "and the last stop when the list got much shorter")
        nav.update(paneStops: .none, for: nil)
        expect(nav.paneCursor == nil && nav.handle(key("j")) == .none, "a page with no pane has no cursor")
    }

    private static func theFieldIsTheCursorWhenTheKeysCameFromThePane() {
        let s = store(artifacts: 0)
        let nav = s.navigator
        expect(nav.handle(key("i")) == .focusCompose && nav.area == .compose && nav.paneCursor == .pullRequest("github.com/owner/repo#1"), "`i` from the list leaves the pane's cursor where it was")
        nav.leaveCompose()
        toPane(s)
        expect(nav.handle(key("i")) == .focusCompose && nav.paneCursor == .compose, "`i` in the pane puts the cursor on the field the keys went into")
    }

    private static func theCursorLookIsTheListsOutlineAndHidesWithTheKeys() {
        expect(DashboardLook.paneItem(isCursor: true, areaFocused: true) == .hovered, "the cursor is the list's cursor outline: the 1pt line, no fill")
        expect(DashboardLook.paneItem(isCursor: true, areaFocused: false) == .rest, "it hides while the pane lacks the keys")
        expect(DashboardLook.paneItem(isCursor: false, areaFocused: true) == .rest, "other stops rest")
        expect(DashboardLook.paneItem(isCursor: false, areaFocused: true).underPointer(true) == .hovered, "and hover stays its own, the same outline")
        let row = PullRequestDisplayRow.make(from: [pr(1, session: "m")], selectedSessionID: nil, sessions: [])[0]
        expect(row.look(base: .hovered) == .hovered && row.look(base: .rest) == .rest, "a pull request row takes the base look it is given")
    }

    private static func anOpenArtifactWidensTheColumnToAShareOfThePage() {
        typealias G = DashboardPageGeometry
        expect(G.columnWidth(viewerOpen: false, pageWidth: 1962) == 640 && G.columnWidth(viewerOpen: false, pageWidth: 2560) == 640, "with no artifact open the column is the pane's 640")
        expect(G.columnWidth(viewerOpen: true, pageWidth: 2560) == 1152, "an open artifact: 45% of a 2560 page, 1152")
        expect(G.columnWidth(viewerOpen: true, pageWidth: 2200) == 990, "45% of 2200")
        expect(G.columnWidth(viewerOpen: true, pageWidth: 1728) == 778 && G.columnWidth(viewerOpen: true, pageWidth: 1512) == 672, "on the sizes without a sidebar: 45% of 1728, and 1512 less what the list's minimum needs")
        expect(G.columnWidth(viewerOpen: true, pageWidth: 1000) == 640, "never under 640")
        // With the sidebar the list keeps its minimum: the column takes what is left of the 45%.
        for page in [1740.0, 1800, 1962, 2000, 2100] {
            let width = G.columnWidth(viewerOpen: true, pageWidth: page)
            let sidebar = DashboardSidebarVisibility.shows(pageWidth: page)
            expect(sidebar == (page >= G.minPageWidthWithSidebar) && width >= 640 && width <= (page * 0.45).rounded(), "\(page): the width is within 640 and 45%, got \(width)")
            expect(G.listWidth(pageWidth: page, sidebarShown: sidebar, columnWidth: width) >= G.minListWidth || width == 640, "\(page): the list keeps its minimum beside the wide column")
        }
        expect(G.columnWidth(viewerOpen: true, pageWidth: 1962) == 862, "1962 gives the column 862, so the sidebar stays and the list keeps its 780")
        expect(G.columnWidth(viewerOpen: true, pageWidth: 1740) == 640, "at the sidebar's own threshold there is no room to widen")
        let wide = G.listWidth(pageWidth: 2560, sidebarShown: true, columnWidth: G.columnWidth(viewerOpen: true, pageWidth: 2560))
        expect(wide == 2560 - 40 - 240 - 20 - 1152 - 20, "the list takes what the wide column leaves")
        // The sidebar is decided by the narrow column, so opening an artifact never hides it (and never clears its filters).
        for page in stride(from: 1000.0, through: 2600, by: 20) {
            expect(DashboardSidebarVisibility.shows(pageWidth: page) == (page >= G.minPageWidthWithSidebar), "\(page): the sidebar's visibility reads the pane's width, not the artifact's")
        }
    }

    private static func theWidthMotionKeepsTheLargerRoomWhileItRuns() {
        var motion = DashboardColumnWidthMotion(width: 640)
        expect(motion.request(width: 862, animated: true, reduceMotion: false) == .animate, "an artifact opening animates")
        expect(motion.layoutWidth == 862 && motion.isRunning && motion.target == 862, "the list takes the wider room at the start, under the growing column")
        motion.finished()
        expect(motion.layoutWidth == 862 && !motion.isRunning, "and keeps it")
        expect(motion.request(width: 640, animated: true, reduceMotion: false) == .animate, "closing it animates")
        expect(motion.layoutWidth == 862 && motion.target == 640, "the list keeps the room while the column narrows")
        expect(motion.request(width: 862, animated: true, reduceMotion: false) == .animate && motion.layoutWidth == 862, "a reversal mid-step keeps the larger room")
        motion.finished()
        expect(motion.request(width: 862, animated: true, reduceMotion: false) == .unchanged, "a request for the width it holds does nothing")
        expect(motion.request(width: 700, animated: false, reduceMotion: false) == .snap && motion.layoutWidth == 700 && !motion.isRunning, "a resize snaps, list and column together")
        expect(motion.request(width: 900, animated: true, reduceMotion: true) == .snap && motion.layoutWidth == 900, "Reduce Motion snaps")
        _ = motion.request(width: 640, animated: true, reduceMotion: false)
        _ = motion.request(width: 640, animated: true, reduceMotion: false)
        motion.finished()
        motion.finished()
        expect(motion.layoutWidth == 640, "the room goes back at the end of a narrowing")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("DashboardPaneCursorTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
