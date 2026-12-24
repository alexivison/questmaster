import Foundation
import QuestmasterCore
import Testing

/// The Worker Log's compact view and its Full transcript switch: the cut each line kind takes, the click that opens a cut
/// line, the home folder shown as `~`, and the switch's key and saved value.
struct WorkerLogCompactTests {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private static let long = String(repeating: "a long line of narration that wraps across the dock ", count: 6)

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        return calendar
    }

    @Test static func blocksKeepEveryLineInOrder() throws {
        func lines(_ count: Int) -> [WorkerChatLine] {
            (0..<count).map { WorkerChatLine(id: "l\($0)", time: "10:00", agent: "claude", segments: []) }
        }
        let all = lines(400)
        let blocks = WorkerChatBlock.blocks(of: all, size: 20)
        expect(blocks.flatMap(\.lines) == all, "the blocks should hold every line once, in order")
        expect(Set(blocks.map(\.id)).count == blocks.count, "each block should have its own id")
        expect((10...40).contains(blocks.count), "400 lines at 20 to a block should make about 20 blocks, made \(blocks.count)")
        expect(blocks.allSatisfy { !$0.lines.isEmpty && $0.lines.count <= 60 }, "no block should be empty or run past three sizes, longest \(blocks.map(\.lines.count).max() ?? 0)")
        expect(WorkerChatBlock.blocks(of: [], size: 20).isEmpty, "no lines should make no block")

        // An arriving line changes the last block only, which is what lets the feed leave the others as drawn.
        let grown = WorkerChatBlock.blocks(of: lines(401), size: 20)
        expect(Array(grown.dropLast()) == Array(blocks.dropLast()) || Array(grown.dropLast()) == blocks, "an arriving line should join the last block or start one, and leave the others equal")

        // Lines leaving the head change only the blocks before the first cut still held, however many leave: the cuts
        // follow the lines, not their places.
        for dropped in [1, 7, 51, 123] {
            let rest = Array(all.dropFirst(dropped))
            let trimmed = WorkerChatBlock.blocks(of: rest, size: 20)
            expect(trimmed.flatMap(\.lines) == rest, "the blocks should hold every line left after \(dropped) leave")
            guard let firstCut = rest.first(where: { WorkerChatBlock.isCut($0.id, size: 20) }),
                  let from = blocks.firstIndex(where: { $0.lines.first?.id == firstCut.id }) else {
                return fail("400 lines should hold a cut after the first \(dropped)")
            }
            let kept = Array(blocks[from...])
            expect(Array(trimmed.suffix(kept.count)) == kept, "dropping \(dropped) head lines should leave every block from the first cut on equal")
            expect(trimmed.count - kept.count <= WorkerChatBlock.longRun, "and only the lines before that cut are cut again, into \(trimmed.count - kept.count) blocks")
        }
        // A first block that starts between two cuts keeps one name while its lines leave, so the view stays and drops a line.
        if let first = blocks.first, first.id == .head, first.lines.count > 1 {
            expect(WorkerChatBlock.blocks(of: Array(all.dropFirst()), size: 20).first?.id == .head, "the head block should keep its name as a line leaves")
        }
    }

    @Test static func compactCutsEachKindToItsLimit() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "thinking", long),
            entry(1, "w1", "say", long),
            entry(2, "w1", "message", long),
            entry(3, "w1", "report", long),
            entry(4, "w1", "instructions", "Investigate the build"),
            entry(5, "w1", "status", "working"),
            entry(6, "w1", "action", "Bash"),
            entry(7, "w1", "summon", "Scout"),
            entry(8, "w1", "mode", "tui"),
            entry(9, "w1", "status", "done"),
        ])
        expect(
            store.lines.map(\.kind) == [.thinking, .speech, .speech, .report, .orders, .cast, .uncut, .uncut, .uncut],
            "each record kind should map to its line kind, with the working status folded into the orders"
        )
        expect(
            try (0..<store.lines.count).map { try limit(store, $0) } == [1, 2, 2, 2, 2, 1, nil, nil, nil],
            "compact should cut thinking and casts to 1 line, speech, reports and orders to 2, and never cut status, summon or mode lines"
        )
    }

    @Test static func aBlockedStatusSaysWhyAndIsCutLikeAReport() throws {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "status", "blocked", reason: "Question: Which branch should this target?"),
            entry(1, "w2", "status", "blocked"),
        ])
        let told = try store.lines.at(0)
        expect(
            told.segments.dropFirst() == [WorkerChatSegment(" [Blocked]", .blocked), WorkerChatSegment(" Question: Which branch should this target?", .normal)],
            "a reason should follow the tag in the speech style, got \(told.segments)"
        )
        expect(told.kind == .blocked && told.action == .status, "it files under Status with a kind of its own")
        expect(try limit(store, 0) == 2 && told.opensOnClick(fullTranscript: false), "compact cuts it to 2 lines and a click opens it")
        store.toggleLineOpen(told.id)
        expect(try limit(store, 0) == nil, "an opened line draws in full")

        let bare = try store.lines.at(1)
        expect(bare.segments.dropFirst() == [WorkerChatSegment(" [Blocked]", .blocked)], "with no reason the tag stands alone, got \(bare.segments)")
        expect(bare.kind == .uncut && !bare.opensOnClick(fullTranscript: false), "a bare tag is never cut")
    }

    @Test static func aSummonWithATaskIsCutLikeACast() throws {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "summon", "Explore", summary: "Find the callers of sortKey"),
            entry(1, "w2", "summon", "Explore"),
        ])
        let told = try store.lines.at(0)
        expect(told.kind == .summon && told.action == .cast, "it files under Cast with a kind of its own")
        expect(try limit(store, 0) == 1 && told.opensOnClick(fullTranscript: false), "compact cuts it to 1 line and a click opens it")
        store.toggleLineOpen(told.id)
        expect(try limit(store, 0) == nil, "an opened line draws in full")
        let bare = try store.lines.at(1)
        expect(bare.kind == .uncut && !bare.opensOnClick(fullTranscript: false), "a summon with no task is never cut")
    }

    @Test static func aCallsWholeDetailDraws() throws {
        let store = makeStore()
        let command = "echo " + String(repeating: "é", count: 195)
        feed(store, [
            entry(0, "w1", "action", "Bash", summary: "Bash: \(command)"),
            entry(60, "w1", "action", "Read", summary: "Read: internal/serve/feed.go"),
            entry(120, "w1", "action", "Edit", summary: "Edit: /Users/name/Code/app/feed.go"),
        ])
        expect(store.lines.map(lastText) == [" \(command)", " internal/serve/feed.go", " ~/Code/app/feed.go"], "got \(store.lines.map(lastText))")
        expect(try limit(store, 0) == 1, "a long detail is still one line in the compact view")
    }

    @Test static func fullTranscriptCutsNoLine() {
        let store = makeStore()
        feed(store, [entry(0, "w1", "thinking", long), entry(1, "w1", "say", long), entry(2, "w1", "report", long)])
        store.toggleFullTranscript()
        expect(store.isFullTranscript, "the switch should turn the full transcript on")
        expect(
            try (0..<store.lines.count).allSatisfy { try limit(store, $0) == nil },
            "the full transcript should draw every line in full"
        )
    }

    @Test static func clickOpensAndClosesOneCutLine() throws {
        let store = makeStore()
        feed(store, [entry(0, "w1", "say", long), entry(1, "w2", "say", long)])
        let first = try store.lines.at(0).id
        let second = try store.lines.at(1).id
        store.toggleLineOpen(first)
        expect(store.openedLineIDs == [first], "a click should open the line clicked")
        expect(try limit(store, 0) == nil && limit(store, 1) == 2, "opening one line should leave the other cut")
        store.toggleLineOpen(second)
        expect(store.openedLineIDs == [first, second], "a click on another cut line should open it as well")
        store.toggleLineOpen(first)
        expect(store.openedLineIDs == [second], "a second click should close the line again")
        expect(try limit(store, 0) == 2, "a closed line should be cut again")
    }

    @Test static func clickChangesNothingOnAnUncutLineOrInTheFullTranscript() throws {
        let store = makeStore()
        feed(store, [entry(0, "w1", "status", "working"), entry(1, "w1", "say", long)])
        let compactRevision = store.revision
        try store.toggleLineOpen(store.lines.at(0).id)
        expect(store.openedLineIDs.isEmpty && store.revision == compactRevision, "a click on a line that is never cut should change nothing")
        store.toggleFullTranscript()
        let fullRevision = store.revision
        try store.toggleLineOpen(store.lines.at(1).id)
        expect(store.openedLineIDs.isEmpty && store.revision == fullRevision, "a click in the full transcript should change nothing")
    }

    @Test static func openedLinesSurviveAPullAndAFold() throws {
        let store = makeStore()
        feed(store, [entry(0, "w1", "say", long), entry(1, "w1", "instructions", "Investigate the build")])
        let say = try store.lines.at(0).id
        let orders = try store.lines.at(1).id
        store.toggleLineOpen(say)
        store.toggleLineOpen(orders)
        // A later pull brings the turn's working status, which folds into the orders line and keeps its id.
        feed(store, [entry(2, "w1", "status", "working")], lastChat: 2)
        expect(store.lines.map(\.id) == [say, orders], "the working status should fold into the orders line, which keeps its id")
        expect(store.openedLineIDs == [say, orders], "opened lines should survive a pull and a fold")
    }

    @Test static func openedLinesSurviveAFilterChange() throws {
        let store = makeStore()
        feed(store, [entry(0, "w1", "say", long), entry(1, "w1", "action", "Bash")])
        let say = try store.lines.at(0).id
        store.toggleLineOpen(say)
        try store.toggleAction(at: #require(WorkerLogAction.allCases.firstIndex(of: .cast)))
        expect(store.lines.allSatisfy { $0.action == .cast }, "the Cast filter should hide the say line")
        store.clearActions()
        expect(store.lines.first?.id == say, "clearing the filter should show the say line again")
        expect(store.openedLineIDs == [say], "a filter should hide a line without closing it")
    }

    @Test static func openedLinesLeaveWithTheirLines() throws {
        let store = makeStore()
        feed(store, (0..<150).map { entry($0, "w1", "say", "line \($0) " + long) })
        let oldest = try store.lines.at(0).id
        let newest = try store.lines.at(149).id
        store.toggleLineOpen(oldest)
        store.toggleLineOpen(newest)
        // Sixty more lines take the history past its cap, which trims it back to the newest 150.
        feed(store, (150..<210).map { entry($0, "w1", "say", "line \($0) " + long) }, lastChat: 210)
        expect(store.lines.count == 150, "the history should trim back to its target")
        expect(!store.lines.contains { $0.id == oldest }, "the oldest line should have been trimmed")
        expect(store.openedLineIDs == [newest], "a trimmed line should leave the opened set, and a line still shown should stay in it")
    }

    @Test static func homeFolderShowsAsTilde() {
        let store = makeStore(home: "/Users/name")
        feed(store, [entry(0, "w1", "say", "Edited /Users/name/x.swift and /Users/namesake/y.swift")])
        expect(
            try lastText(store.lines.at(0)) == " Edited ~/x.swift and /Users/namesake/y.swift",
            "the home folder should show as ~ in a line's text, and a namesake should keep its path"
        )
        let verbatim = makeStore(home: "")
        feed(verbatim, [entry(0, "w1", "say", "Edited /Users/name/x.swift")])
        expect(try lastText(verbatim.lines.at(0)) == " Edited /Users/name/x.swift", "an empty home should rewrite nothing")
    }

    @Test static func homeFolderRewriteStopsAtPathBoundaries() {
        let cases: [(text: String, expected: String)] = [
            ("/Users/name/x", "~/x"),
            ("/Users/name", "~"),
            ("/Users/name.", "~."),
            ("/Users/namesake", "/Users/namesake"),
            ("/Users/name_2/a", "/Users/name_2/a"),
            ("/Users/name.bak/x", "/Users/name.bak/x"),
            ("/opt/Users/name/a", "/opt/Users/name/a"),
            ("see /Users/name/a and /Users/name/b", "see ~/a and ~/b"),
            ("(/Users/name/a) x=/Users/name", "(~/a) x=~"),
            ("no path here", "no path here"),
            ("", ""),
            ("caf\u{E9} at /Users/name/a", "caf\u{E9} at ~/a"),
            ("caf\u{E9}, no path", "caf\u{E9}, no path"),
        ]
        for (text, expected) in cases {
            let actual = WorkerChatHomePath.abbreviate(text, home: "/Users/name")
            expect(actual == expected, "\(text) should read \(expected), got \(actual)")
        }
        // A home folder outside ASCII matches however the text spells its characters.
        let accented = WorkerChatHomePath.abbreviate("/Users/rene\u{301}/x", home: "/Users/ren\u{E9}")
        expect(accented == "~/x", "a home folder spelled with a combining accent should still read ~, got \(accented)")
    }

    @Test static func fullTranscriptSwitchTogglesAndSaves() {
        var saved: [Bool] = []
        let store = WorkerChatStore(calendar: calendar, homeDirectory: "/Users/name", isFullTranscript: false, saveFullTranscript: { saved.append($0) })
        expect(!store.isFullTranscript, "compact should be the default")
        store.toggleFullTranscript()
        expect(store.isFullTranscript && saved == [true], "the switch should turn on and be saved")
        feed(store, [entry(0, "w1", "say", "hello")])
        expect(store.handle(.toggleTranscript), "t should be taken while a master is attached")
        expect(!store.isFullTranscript && saved == [true, false], "t should switch back to compact and be saved")
        let detached = WorkerChatStore()
        expect(!detached.handle(.toggleTranscript) && !detached.isFullTranscript, "t should pass through with no master attached")
    }

    @Test static func transcriptKeyIsT() {
        let t = Keymap.KeyPress(keyCode: 17, character: "t")
        expect(Keymap.matches(t, .toggleTranscript), "t should be the Full transcript key")
        expect(Keymap.badgeCharacter(for: .toggleTranscript) == "T", "the tooltip should name the key T")
        expect(!Keymap.matches(Keymap.KeyPress(keyCode: 17, character: "T", modifiers: [.shift]), .toggleTranscript), "shift-t is not t")
        expect(!Keymap.matches(Keymap.KeyPress(keyCode: 17, character: "t", modifiers: [.command]), .toggleTranscript), "command-t is not t")
        expect(WorkerLogFilterKey.resolve(t, command: nil, menuIsOpen: false) == .toggleTranscript, "t should switch with the dropdown closed")
        expect(WorkerLogFilterKey.resolve(t, command: nil, menuIsOpen: true) == .toggleTranscript, "t should switch with the dropdown open")
        expect(
            WorkerLogFilterKey.resolve(Keymap.KeyPress(keyCode: 3, character: "f"), command: nil, menuIsOpen: false) == .toggleMenu,
            "f should still toggle the dropdown"
        )
    }

    @Test static func transcriptPreferenceRoundTrips() {
        let suite = "questmaster.worker-log-compact-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return fail("test preferences should be available")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(!WorkerLogTranscriptPreference.isOn(in: defaults), "compact should be the saved default")
        WorkerLogTranscriptPreference.save(true, in: defaults)
        expect(WorkerLogTranscriptPreference.isOn(in: defaults), "the full transcript should be kept")
        WorkerLogTranscriptPreference.save(false, in: defaults)
        expect(!WorkerLogTranscriptPreference.isOn(in: defaults), "compact should be kept too")
    }

    private static func makeStore(home: String = "/Users/name") -> WorkerChatStore {
        WorkerChatStore(calendar: calendar, homeDirectory: home)
    }

    /// 2026-12-04 09:00:00 Tokyo plus `seconds`.
    private static func date(_ seconds: Int) -> Date {
        DateComponents(calendar: calendar, timeZone: tokyo, year: 2026, month: 12, day: 4, hour: 9).date!.addingTimeInterval(TimeInterval(seconds))
    }

    private static func entry(
        _ seconds: Int, _ worker: String, _ kind: String, _ text: String, summary: String? = nil, reason: String? = nil
    ) -> WorkerFeedEntry {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return WorkerFeedEntry(
            timestamp: formatter.string(from: date(seconds)),
            workerID: worker,
            workerTitle: worker == "w1" ? "Worker One" : "Worker Two",
            kind: kind,
            text: text,
            summary: summary,
            reason: reason
        )
    }

    /// The master m with workers w1 and w2. `lastChat` moves w1's last chat to that second, so a later call pulls again.
    private static func group(lastChat: Int? = nil) -> [TrackerSession] {
        var worker = TrackerSession(id: "w1", title: "Worker One", repoName: "Repo", agent: "codex", role: "worker", parentID: "m")
        if let lastChat {
            worker.lastChatAt = date(lastChat)
        }
        return [
            TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master"),
            worker,
            TrackerSession(id: "w2", title: "Worker Two", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
        ]
    }

    /// One pull: opens the master's dock (or pulls again when `lastChat` moves) and applies `entries`.
    private static func feed(_ store: WorkerChatStore, _ entries: [WorkerFeedEntry], lastChat: Int? = nil) {
        guard let request = store.sync(selectedSessionID: "m", sessions: group(lastChat: lastChat), isVisible: true) else {
            return fail("the dock should pull")
        }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request)
    }

    /// The most lines line `index` draws, given the store's mode and opened lines.
    private static func limit(_ store: WorkerChatStore, _ index: Int) throws -> Int? {
        let line = try store.lines.at(index)
        return line.visibleLineLimit(fullTranscript: store.isFullTranscript, isOpened: store.openedLineIDs.contains(line.id))
    }

    private static func lastText(_ line: WorkerChatLine) -> String {
        line.segments.last?.text ?? ""
    }
}
