import Foundation
import QuestmasterCore
import Testing

struct WorkerChatTests {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        return calendar
    }

    // MARK: - Lines

    @Test static func namesAreCappedAtSixteenCharacters() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "say", "hi", title: "exactly-16-chars"),
            entry(1, "w2", "say", "hi", title: "short"),
            entry(2, "w3", "say", "hi", title: "this title is much longer than sixteen"),
        ], tracker: false)
        expect(try segments(store, 0).first?.text == "exactly-16-chars:", try "a 16-character name should stay whole, got \(segments(store, 0))")
        expect(try segments(store, 1).first?.text == "short:", "a short name should stay as is")
        expect(try segments(store, 2).first?.text == "this title is mu…:", try "a longer name should cut to 16 characters plus an ellipsis, got \(segments(store, 2))")
    }

    @Test static func statusLinesAreTheColouredTagAlone() throws {
        let store = makeStore()
        try feed(store, [entry(0, "w1", "status", "working"), entry(1, "w2", "status", "done"), entry(2, "w1", "status", "blocked")])
        expect(
            try segments(store, 0) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" [Awoken]", .working)],
            try "a Working with no orders should be its tag alone, got \(segments(store, 0))"
        )
        expect(try segments(store, 1) == [WorkerChatSegment("Worker Two:", .name), WorkerChatSegment(" [Rest]", .done)], try "a Done with no turn start and no words should be its tag alone, got \(segments(store, 1))")
        expect(try segments(store, 2) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" [Blocked]", .blocked)], try "blocked line mismatch: \(segments(store, 2))")
        expect(store.lines.allSatisfy { $0.action == .status && $0.kind == .uncut }, "bare status lines file under Status and are never cut")
    }

    /// Thinking is speech, not an event: the name, then the text, muted, with no verb and no bracketed tag. Blank thinking
    /// shows nothing, and paragraphs stay as written.
    @Test static func thinkingIsMutedSpeechWithNoVerbOrTag() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "thinking", "The test failed on the second case.\n\nI will read it first."),
            entry(1, "w1", "thinking", "  \n "),
        ])
        expect(store.lines.count == 1, "a blank thinking entry should produce no line, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" The test failed on the second case.\n\nI will read it first.", .thinking)],
            try "thinking should be muted plain text and keep its paragraphs, got \(segments(store, 0))"
        )
        expect(try store.lines.at(0).action == .thinking, try "and file under Thinking, got \(store.lines.at(0).action)")
    }

    @Test static func idleAndUnknownEntriesAreNotShown() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "status", "idle"),
            entry(1, "w1", "status", "stopped"),
            entry(2, "w1", "mystery", "text"),
            entry(3, "w1", "say", "   "),
        ])
        expect(store.lines.isEmpty, "idle, unknown and blank entries should not produce lines, got \(store.lines)")
    }

    @Test static func messageKeepsParagraphsAndItemTagsCarryTheirRarity() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "message", "First paragraph.\n\nSecond paragraph."),
            entry(1, "w1", "report", "Tests pass."),
            entry(2, "w1", "instructions", "Write the migration first."),
        ])
        expect(
            try segments(store, 0) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" First paragraph.\n\nSecond paragraph.", .normal)],
            try "message should stay plain text and keep its paragraphs, got \(segments(store, 0))"
        )
        expect(
            try segments(store, 1) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Tidings]", .rarity(.rare)),
                WorkerChatSegment(" Tests pass.", .normal),
            ],
            try "report line mismatch: \(segments(store, 1))"
        )
        expect(
            try segments(store, 2) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Scroll]", .rarity(.epic)),
                WorkerChatSegment(" Write the migration first.", .normal),
            ],
            try "instructions line mismatch: \(segments(store, 2))"
        )
    }

    /// The orders read as the master wrote them, without the heading marks their first line may start with. A `#` that
    /// marks no heading stays, as do the marks of later lines.
    @Test static func ordersDropTheHeadingMarksOfTheirFirstLine() throws {
        func words(_ text: String) throws -> String {
            let store = makeStore()
            try feed(store, [entry(0, "w1", "instructions", text)])
            return try store.lines.at(0).segments.dropFirst(2).map(\.text).joined()
        }
        expect(try words("# Sort the log") == " Sort the log", "one mark and its space should go")
        expect(try words("  ### Sort the log\n\n## Why\nbecause") == " Sort the log\n\n## Why\nbecause", "only the first line's marks should go")
        expect(try words("#912 is broken") == " #912 is broken", "an issue number is no heading")
        expect(try words("Sort # this") == " Sort # this", "a mark inside the line stays")
        expect(try words("##") == " ##", "marks with nothing after them are all there is to say")
    }

    /// A report's own text follows its tag, trimmed and laid out as a message is: paragraphs and line breaks stay in the
    /// segment, and the closing message the worker sends after it is a separate line.
    @Test static func reportShowsItsTextAndKeepsParagraphs() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "report", "\n  Done.\n\n- one\n- two  \n"),
            entry(1, "w1", "message", "Anything else?"),
        ])
        expect(store.lines.count == 2, "the report and the message after it should be two lines, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Tidings]", .rarity(.rare)),
                WorkerChatSegment(" Done.\n\n- one\n- two", .normal),
            ],
            try "a multi-line report should keep its line breaks, got \(segments(store, 0))"
        )
        expect(try segments(store, 1).last == WorkerChatSegment(" Anything else?", .normal), try "the closing message should stay its own line, got \(segments(store, 1))")
        expect(store.lines.map(\.action) == [.status, .message], "a report files under Status and a message under Message, got \(store.lines.map(\.action))")
    }

    /// The Working status that follows orders is the turn they started: one line, "[Scroll] text", at the
    /// orders' time and with the orders' id.
    @Test static func ordersAbsorbTheWorkingStatusThatFollows() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(90, "w1", "status", "working"),
            entry(120, "w1", "say", "starting"),
        ])
        expect(store.lines.count == 2, "orders and the Working after them should be one line, then the say, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Scroll]", .rarity(.epic)),
                WorkerChatSegment(" Write the migration first.", .normal),
            ],
            try "folded orders line mismatch: \(segments(store, 0))"
        )
        expect(try store.lines.at(0).id == "e0" && store.lines.at(0).time == "09:00", try "the folded line keeps the orders' id and time, got \(store.lines.at(0).id) at \(store.lines.at(0).time)")
        expect(try store.lines.at(0).action == .status && store.lines.at(0).workerID == "w1", "and files under Status for its worker")
        expect(try lastText(store.lines.at(1)) == " starting", try "the line after the fold should be the next record, got \(lastText(store.lines.at(1)))")
    }

    /// Another worker's line between the orders and the Working does not break the fold, and keeps its own place.
    @Test static func ordersFoldPastAnotherWorkersLine() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(1, "w2", "say", "hello"),
            entry(2, "w2", "action", "Read"),
            entry(3, "w1", "status", "working"),
        ])
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(tails == [" [Scroll] Write the migration first.", " hello", " [Read]"], "the Working should fold into the orders across Worker Two's lines, got \(tails)")
        expect(store.lines.map(\.workerID) == ["w1", "w2", "w2"], "each line keeps its worker, got \(store.lines.map(\.workerID))")
    }

    /// Only the same worker's very next record folds, and only a Working one: a Cast, a message, a Done, a Blocked or a
    /// second orders closes the fold, and a second Working stays a status line.
    @Test static func ordersStayApartFromAnythingButTheNextWorking() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "instructions", "one"),
            entry(1, "w1", "action", "Bash"),
            entry(2, "w1", "status", "working"),
            entry(10, "w1", "instructions", "two"),
            entry(11, "w1", "say", "ok"),
            entry(12, "w1", "status", "working"),
            entry(20, "w1", "instructions", "three"),
            entry(21, "w1", "status", "done"),
            entry(22, "w1", "status", "working"),
            entry(30, "w1", "instructions", "four"),
            entry(31, "w1", "status", "blocked"),
            entry(40, "w1", "instructions", "five"),
            entry(41, "w1", "instructions", "six"),
            entry(42, "w1", "status", "working"),
            entry(43, "w1", "status", "working"),
        ])
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            tails == [
                " [Scroll] one", " [Bash]", " [Awoken]",
                " [Scroll] two", " ok", " [Awoken]",
                " [Scroll] three", " [Rest] 9s", " [Awoken]",
                " [Scroll] four", " [Blocked]",
                " [Scroll] five", " [Scroll] six", " [Awoken]",
            ],
            "only a Working straight after the orders should fold, got \(tails)"
        )
    }

    @Test static func workingOnItsOwnKeepsItsStatusLine() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "status", "working"),
            entry(1, "w2", "instructions", "for the other worker"),
            entry(2, "w1", "status", "working"),
        ])
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            tails == [" [Awoken]", " [Scroll] for the other worker", " [Awoken]"],
            "a Working with no orders of its own worker before it should keep its line, got \(tails)"
        )
        expect(try segments(store, 0).last == WorkerChatSegment(" [Awoken]", .working), try "and its working colour, got \(segments(store, 0))")
    }

    /// The store rebuilds every line from its records, so a Working that arrives in a later pull folds into the orders
    /// line already on screen: the line, its id and the revision stay as they were.
    @Test static func workingArrivingLateFoldsIntoTheOrdersLine() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "instructions", "Write the migration first.")]), for: first)
        let before = store.lines
        let revision = store.revision
        expect(try before.count == 1 && lastText(before.at(0)) == " Write the migration first.", "the orders alone should show their line, got \(before)")

        _ = store.receive(WorkerFeedPayload(entries: [entry(5, "w1", "status", "working")]), for: first)
        expect(store.lines == before, "a late Working should fold into the orders line, got \(store.lines)")
        expect(store.revision == revision, "and change nothing the view would redraw")

        _ = store.receive(WorkerFeedPayload(entries: [entry(6, "w1", "say", "starting")]), for: first)
        expect(store.lines.count == 2 && store.lastUpdateAppended, "the next line should still append below, got \(store.lines.count)")
    }

    /// A folded line shows two records. A trim that drops the line takes both, so the Working must not come back on its
    /// own at the next rebuild.
    @Test static func foldedOrdersAreTrimmedWithTheirWorkingRecord() throws {
        let store = makeStore()
        let first = try open(store)
        let early = [entry(0, "w1", "instructions", "Write the migration first."), entry(1, "w1", "status", "working")]
        let late = (0..<WorkerChatStore.maxLines).map { entry(60 + TimeInterval($0), "w2", "say", "line \($0)") }
        _ = store.receive(WorkerFeedPayload(entries: early + late), for: first)
        expect(store.lines.count == WorkerChatStore.trimTarget, "the overflow should trim to \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        expect(!store.lines.contains { $0.workerID == "w1" }, "the trim should drop the folded orders line")

        var renamed = group()
        renamed[2].title = "Worker Two renamed"
        _ = store.sync(selectedSessionID: "m", sessions: renamed, isVisible: true)
        expect(!store.lines.contains { $0.workerID == "w1" }, "a rebuild should not bring the dropped Working back as a line, got \(store.lines.filter { $0.workerID == "w1" })")
        expect(store.lines.count == WorkerChatStore.trimTarget, "and keep the trimmed history, got \(store.lines.count)")
    }

    @Test static func summonAndDismissLinesNameTheFamiliar() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "summon", "Explore"),
            entry(1, "w1", "dismiss", "general-purpose"),
            entry(2, "w1", "summon", "  "),
        ])
        expect(store.lines.count == 2, "a blank familiar name should not produce a line, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Summon]", .rarity(.common)),
                WorkerChatSegment(" Explore", .normal),
            ],
            try "summon line mismatch: \(segments(store, 0))"
        )
        expect(
            try segments(store, 1) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Banish]", .rarity(.common)),
                WorkerChatSegment(" general-purpose", .normal),
            ],
            try "a dismiss with no summon held should draw its own line, got \(segments(store, 1))"
        )
        expect(store.lines.allSatisfy { $0.action == .cast }, "summon and dismiss lines should both file under Cast, got \(store.lines.map(\.action))")
    }

    /// A dismiss joins the same worker's newest summon of that name still out, whatever stands between, and adds the time
    /// between the two. The line keeps the summon's id, time and place.
    @Test static func dismissesFoldIntoTheirSummonsWithTheTimeBetween() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "summon", "Explore"),
            entry(10, "w1", "summon", "Explore"),
            entry(11, "w2", "summon", "Explore"),
            entry(20, "w1", "summon", "Plan"),
            entry(30, "w1", "say", "waiting"),
            entry(100, "w1", "dismiss", "Explore"),
        ])
        expect(
            tails(store) == [" [Summon] Explore", " [Summon] Explore 1m30s", " [Summon] Explore", " [Summon] Plan", " waiting"],
            "the dismiss should join the newest Explore of its own worker, got \(tails(store))"
        )
        expect(
            try segments(store, 1).last == WorkerChatSegment(" 1m30s", .muted),
            try "the time should be a muted note, got \(segments(store, 1))"
        )
        expect(try store.lines.at(1).id == "e1" && store.lines.at(1).time == "09:00", "the paired line keeps the summon's id and time")

        let both = makeStore()
        try feed(both, [
            entry(0, "w1", "summon", "Explore"),
            entry(10, "w1", "summon", "Explore"),
            entry(30, "w1", "dismiss", "Explore"),
            entry(100, "w1", "dismiss", "Explore"),
            entry(110, "w1", "dismiss", "Explore"),
        ])
        expect(
            tails(both) == [" [Summon] Explore 1m40s", " [Summon] Explore 20s", " [Banish] Explore"],
            "two out at once should each take one dismiss, and a third has none to join, got \(tails(both))"
        )
    }

    /// A summon reads its sub-agent's task from its own summary or from the task entry with its id, which can come first.
    @Test static func summonLinesSayTheSubAgentsTask() throws {
        let store = makeStore()
        let request = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [
            entry(0, "w1", "task", "Find the callers of sortKey", id: "a1"),
            entry(1, "w1", "summon", "Explore", id: "a1"),
            entry(2, "w1", "summon", "Plan", summary: "Draft the steps", id: "p1"),
            entry(3, "w1", "summon", "Explore", id: "a2"),
            entry(4, "w1", "task", "Nobody summoned this", id: "a9"),
        ]), for: request)
        expect(
            tails(store) == [" [Summon] Explore · Find the callers of sortKey", " [Summon] Plan · Draft the steps", " [Summon] Explore"],
            "a running summon should say its task, and a task entry draws nothing, got \(tails(store))"
        )

        _ = store.receive(WorkerFeedPayload(entries: [
            entry(91, "w1", "dismiss", "Explore", id: "a1"),
            entry(92, "w1", "task", "Count the files", id: "a2"),
        ]), for: request)
        expect(
            tails(store) == [" [Summon] Explore 1m30s · Find the callers of sortKey", " [Summon] Plan · Draft the steps", " [Summon] Explore · Count the files"],
            "the dismiss should join its own summon by id, not the newest of its name, got \(tails(store))"
        )
        expect(
            try segments(store, 0).dropFirst() == [
                WorkerChatSegment(" [Summon]", .rarity(.common)),
                WorkerChatSegment(" Explore", .normal),
                WorkerChatSegment(" 1m30s", .muted),
                WorkerChatSegment(" ·", .muted),
                WorkerChatSegment(" Find the callers of sortKey", .normal),
            ],
            try "the time and the dot should be muted, got \(segments(store, 0))"
        )
    }

    /// A task entry is not a line, so it comes between nothing: a say still gives its words to the Done, and a run goes on.
    @Test static func taskEntriesBreakNoFold() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "task", "Look around", id: "a1"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "say", "Finished."),
            entry(4, "w1", "task", "Look again", id: "a2"),
            entry(5, "w1", "status", "done"),
        ])
        expect(tails(store) == [" [Bash](x2)", " [Rest] Finished."], "got \(tails(store))")
    }

    @Test static func aLineTrimKeepsAKeptSummonsTask() throws {
        let store = makeStore()
        var entries = (0..<WorkerChatStore.maxLines).map { entry(TimeInterval($0), "w1", "say", "line \($0)") }
        let end = TimeInterval(WorkerChatStore.maxLines)
        entries += [entry(end, "w1", "summon", "Explore", id: "a1"), entry(end + 1, "w1", "task", "Look around", id: "a1")]
        try feed(store, entries + [entry(end + 2, "w1", "say", "after the summon")])
        expect(store.lines.count < WorkerChatStore.maxLines, "the trim should have run, got \(store.lines.count) lines")
        expect(tails(store).contains(" [Summon] Explore · Look around"), "the kept summon should still say its task, got \(tails(store).suffix(2))")
    }

    /// A summon is a non-action entry, so it closes the worker's open run. A dismiss that joins its summon draws nothing, so
    /// it cuts no run.
    @Test static func summonLinesCutCastRunsAndPairedDismissesDoNot() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "summon", "Explore"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "dismiss", "Explore"),
            entry(4, "w1", "action", "Bash"),
        ])
        expect(tails(store) == [" [Bash]", " [Summon] Explore 2s", " [Bash](x2)"], "got \(tails(store))")
        expect(store.lines.map(\.action) == [.cast, .cast, .cast], "line actions mismatch: \(store.lines.map(\.action))")
    }

    /// A switch to the TUI is "[Possessed]", a return to headless "[Released]", both in the Possession colour; only an idle
    /// return says so, muted, after the tag. The reason changes nothing else.
    @Test static func modeLinesArePossessedAndReleased() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "mode", "tui", reason: "jump"),
            entry(1, "w1", "mode", "headless", reason: "manual"),
            entry(2, "w1", "mode", "tui"),
            entry(3, "w1", "mode", "headless", reason: "idle"),
        ])
        let possessed = [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" [Possessed]", .possession)]
        let released = [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" [Released]", .possession)]
        expect(store.lines.count == 4, "every mode entry should produce a line, got \(store.lines.count)")
        expect(try segments(store, 0) == possessed, try "a jump to the TUI should read as possession, got \(segments(store, 0))")
        expect(try segments(store, 1) == released, try "a manual return should read as a release, got \(segments(store, 1))")
        expect(try segments(store, 2) == possessed, try "a switch with no reason should read as possession, got \(segments(store, 2))")
        expect(try segments(store, 3) == released + [WorkerChatSegment(" idle", .muted)], try "an idle return should end with a muted idle, got \(segments(store, 3))")
        expect(store.lines.allSatisfy { $0.action == .status }, "mode lines should file under Status, got \(store.lines.map(\.action))")
    }

    /// A blocked call reads "[Ward] command (rule)": the tag in the Blocked colour, the rule a muted note, and no note when
    /// the entry names no rule. It files under Status and is never cut.
    @Test static func guardBlocksNameTheRuleAndKeepTheirOwnLine() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(1, "w1", "guard", "rm -rf ~/x"),
        ])
        expect(store.lines.count == 2, "every guard entry should produce a line, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Ward]", .blocked),
                WorkerChatSegment(" pkill node", .normal),
                WorkerChatSegment(" (process-kill)", .muted),
            ],
            try "a blocked call should name its rule as a muted note, got \(segments(store, 0))"
        )
        expect(try lastText(store.lines.at(1)) == " rm -rf ~/x", try "a blocked call with no rule should end at its command, got \(lastText(store.lines.at(1)))")
        expect(store.lines.allSatisfy { $0.action == .status && $0.kind == .uncut }, "blocked calls should file under Status and never be cut, got \(store.lines.map { ($0.action, $0.kind) })")
    }

    /// A compaction is one Status line: "[Compacting] auto" while it runs, then "[Compacting] auto, 41s", "failed, 41s" (the
    /// tag red) or, when a later event only showed it was over, "auto, ended", which claims no success and no time.
    @Test static func compactionIsOneLineFromStartToEnd() throws {
        func lines(_ entries: [WorkerFeedEntry]) throws -> [String] {
            let store = makeStore()
            try feed(store, entries)
            return tails(store)
        }
        func finish(_ text: String, _ ms: Int?, reason: String? = "auto") -> WorkerFeedEntry {
            WorkerFeedEntry(timestamp: timestamp(41), workerID: "w1", workerTitle: "Worker One", kind: "compact", text: text, reason: reason, durationMS: ms)
        }
        let start = entry(0, "w1", "compact", "compacting", reason: "auto")
        expect(try lines([start]) == [" [Compacting] auto"], "a start names its trigger")
        expect(try lines([start, finish("compacted", 41_400)]) == [" [Compacting] auto, 41s"], "a finish should fold into its start")
        expect(try lines([start, finish("failed", 65_000)]) == [" [Compacting] failed, 1m05s"], "a failure should fold into its start")
        expect(try lines([start, finish("ended", 5_000)]) == [" [Compacting] auto, ended"], "an ended compaction never shows a time, even a sent one")
        expect(try lines([entry(0, "w1", "compact", "compacting", reason: "manual")]) == [" [Compacting] manual"], "a manual start names its trigger")
        expect(try lines([entry(0, "w1", "compact", "compacting")]) == [" [Compacting]"], "a start with no reason names no trigger")
        expect(try lines([entry(0, "w1", "compact", "compacting", reason: "threshold")]) == [" [Compacting]"], "an unknown trigger is not named")

        expect(try lines([finish("compacted", 41_000)]) == [" [Compacting] auto, 41s"], "a finish with no start held draws its own line")
        expect(try lines([finish("compacted", nil, reason: nil)]) == [" [Compacting]"], "a finish with no time and no trigger names none")
        expect(try lines([finish("failed", 3_000)]) == [" [Compacting] failed, 3s"], "an orphan failure says so")
        expect(try lines([finish("ended", nil, reason: nil)]) == [" [Compacting] ended"], "an orphan ended says so")
        let duration = WorkerChatLineBuilder.durationText
        expect(duration(400) == "<1s" && duration(59_400) == "59s" && duration(59_600) == "1m00s" && duration(3_725_000) == "1h02m",
            "durations should read <1s, 59s, 1m00s, 1h02m")

        let store = makeStore()
        try feed(store, [
            start,
            entry(10, "w1", "status", "blocked"),
            entry(11, "w2", "say", "meanwhile"),
            finish("failed", 3_000),
        ])
        expect(tails(store) == [" [Compacting] failed, 3s", " [Blocked]", " meanwhile"], "the end should reach its start past other lines, got \(tails(store))")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Compacting]", .blocked),
                WorkerChatSegment(" failed, 3s", .muted),
            ],
            try "a failed compaction's tag takes the Blocked colour, got \(segments(store, 0))"
        )
        expect(try store.lines.at(0).id == "e0" && store.lines.at(0).time == "09:00", "the line keeps the start's id and time")
        let running = makeStore()
        try feed(running, [start])
        expect(try segments(running, 0).at(1) == WorkerChatSegment(" [Compacting]", .compacting), "a start's tag takes the compacting colour")
        expect(store.lines.first?.action == .status && store.lines.first?.kind == .uncut, "compaction lines file under Status and are never cut")
    }

    /// An entry whose text is none of the four is dropped, and a compaction line ends a worker's open Cast run and orders fold.
    @Test static func compactionLinesIgnoreWhatTheyDoNotKnowAndEndFolds() throws {
        let unknown = makeStore()
        try feed(unknown, [entry(0, "w1", "compact", "paused")])
        expect(unknown.lines.isEmpty, "a compact entry of unknown text should be dropped")

        let runs = makeStore()
        try feed(runs, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "compact", "compacting", reason: "manual"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(
            tails(runs) == [" [Bash]", " [Compacting] manual", " [Bash]"],
            "a compaction line should end a Cast run"
        )
        let orders = makeStore()
        try feed(orders, [
            entry(0, "w1", "instructions", "Go."),
            entry(1, "w1", "compact", "compacting", reason: "auto"),
            entry(2, "w1", "status", "working"),
        ])
        expect(orders.lines.count == 3, "a compaction line should close the orders fold, so the Working keeps its own line, got \(orders.lines.count)")
    }

    /// A blocked call ends a worker's open orders fold and Cast run, and cuts another worker's run on the All tab, as a
    /// status line does. Its place in time stays true, so the calls either side of it read as two runs.
    @Test static func guardBlocksEndFoldsLikeAStatus() throws {
        let orders = makeStore()
        try feed(orders, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(1, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "status", "working"),
        ])
        let orderTails = orders.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            orderTails == [" [Scroll] Write the migration first.", " [Ward] pkill node (process-kill)", " [Awoken]"],
            "a blocked call should close the orders fold, so the Working reads as its own line, got \(orderTails)"
        )
        expect(orders.lines.first?.id == "e0", "the orders line keeps its own id, got \(orders.lines.first?.id ?? "none")")

        let runs = makeStore()
        try feed(runs, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "action", "Bash"),
        ])
        let runTails = runs.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            runTails == [" [Bash]", " [Ward] pkill node (process-kill)", " [Bash]"],
            "a blocked call should end a Cast run, so the calls either side read as two runs, got \(runTails)"
        )

        let others = makeStore()
        try feed(others, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "action", "Bash"),
        ])
        let otherTails = others.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            otherTails == [" [Bash]", " [Ward] pkill node (process-kill)", " [Bash]"],
            "another worker's blocked call should cut Worker One's run, got \(otherTails)"
        )

        let statusOthers = makeStore()
        try feed(statusOthers, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "status", "done"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(statusOthers.lines.count == others.lines.count, "another worker's status should cut a run the same way as its blocked call, got \(statusOthers.lines.count) lines")
    }

    /// Text is exactly `tui` or `headless`; any other mode text is skipped, and a reason is only read on a return. A mode
    /// entry is a non-action, so it closes the worker's open Cast run.
    @Test static func modeLinesIgnoreWhatTheyDoNotKnow() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "mode", "TUI"),
            entry(1, "w1", "mode", "future-mode"),
            entry(2, "w1", "mode", "  "),
            entry(3, "w1", "mode", "tui", reason: "idle"),
            entry(4, "w1", "mode", "headless", reason: "someday"),
        ])
        expect(store.lines.count == 2, "only exact tui and headless text should produce lines, got \(store.lines.count)")
        expect(try segments(store, 0).count == 2, try "an idle reason on a switch to the TUI should add nothing, got \(segments(store, 0))")
        expect(try segments(store, 1).count == 2, try "an unknown reason should add nothing, got \(segments(store, 1))")

        let run = makeStore()
        try feed(run, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "mode", "tui", reason: "jump"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(run.lines.map(\.action) == [.cast, .status, .cast], "a mode line should stand between two Cast lines, got \(run.lines.map(\.action))")
    }

    /// `reason` is optional on the wire, and a kind this app does not know still decodes (the store then skips it).
    @Test static func modeEntriesDecodeWithAndWithoutAReason() throws {
        let json = """
        {"entries":[
          {"timestamp":"2026-10-07T00:00:00Z","worker_id":"w1","worker_title":"Worker One","kind":"mode","text":"headless","reason":"idle"},
          {"timestamp":"2026-10-07T00:00:01Z","worker_id":"w1","kind":"mode","text":"tui"},
          {"timestamp":"2026-10-07T00:00:02Z","worker_id":"w1","kind":"from-the-future","text":"x","reason":"y","extra":{"a":1}}
        ],"cursors":{},"has_more":{}}
        """
        guard let payload = try? JSONDecoder().decode(WorkerFeedPayload.self, from: Data(json.utf8)) else {
            return fail("a feed with mode entries and an unknown kind should decode")
        }
        expect(payload.entries.map(\.kind) == ["mode", "mode", "from-the-future"], "kinds mismatch: \(payload.entries.map(\.kind))")
        expect(payload.entries.map(\.reason) == ["idle", nil, "y"], "reasons mismatch: \(payload.entries.map(\.reason))")

        let store = makeStore()
        try feed(store, payload.entries)
        expect(store.lines.count == 2, "the store should show the two mode entries and skip the unknown kind, got \(store.lines.count)")
        expect(try segments(store, 0).last == WorkerChatSegment(" idle", .muted), try "the decoded idle reason should reach the line, got \(segments(store, 0))")
    }

    @Test static func actionRunCollapsesWithCountsAndNoCommas() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "action", "Edit"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "action", "Edit"),
            entry(4, "w1", "action", "Edit"),
            entry(5, "w1", "action", "Edit"),
            entry(6, "w1", "action", "Bash"),
        ])
        expect(store.lines.count == 1, "one run should be one line, got \(store.lines.count)")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Bash](x3) [Edit](x4)", .rarity(.common)),
            ],
            try "collapsed run mismatch: \(segments(store, 0))"
        )

        let single = makeStore()
        try feed(single, [entry(0, "w1", "action", "Bash")])
        expect(try segments(single, 0).last?.text == " [Bash]", try "a single call should show no count, got \(segments(single, 0))")
    }

    @Test static func actionRunSplitsAtCalendarMinute() throws {
        let store = makeStore()
        try feed(store, [
            entry(5, "w1", "action", "Bash"),
            entry(20, "w1", "action", "Edit"),
            entry(60, "w1", "action", "Bash"),
        ])

        let entries = store.lines
        expect(entries.map(\.time) == ["09:00", "09:01"], "a run should be stamped with its first action's minute, got \(entries.map(\.time))")
        expect(entries.count == 2, "same-minute actions should fold and the next minute should split, got \(entries.count)")
        expect(try entries.at(0).segments.dropFirst().map(\.text) == [" [Bash] [Edit]"], try "same-minute actions should fold, got \(entries.at(0).segments)")
        expect(try entries.at(1).segments.dropFirst().map(\.text) == [" [Bash]"], try "the next-minute action should start a fresh run, got \(entries.at(1).segments)")
    }

    @Test static func timestampsKeepFormatterOrderingAndStableTies() throws {
        let store = makeStore()
        let first = try open(store)
        func item(_ timestamp: String, _ text: String) -> WorkerFeedEntry {
            WorkerFeedEntry(timestamp: timestamp, workerID: "w1", kind: "say", text: text)
        }
        let entries = [
            item("2026-10-07T00:00:00.123999999Z", "first 123"),
            item("2026-10-07T00:00:00Z", "first second"),
            item("2026-10-07T00:00:00.123000001Z", "second 123"),
            item("2026-10-07T00:00:00.000999999Z", "second second"),
            item("2026-10-07T00:00:00.1Z", "100"),
            item("2026-10-07T00:00:00.12Z", "120"),
            item("2026-10-07T09:00:00.123+09:00", "third 123"),
            item("2026-10-06T19:30:00.123-04:30", "fourth 123"),
            // The old formatter accepts these persisted, noncanonical forms too.
            item("2026-10-07T00:00:00.123Zsuffix", "fifth 123"),
            item("2026-10-07T09:00:00.123+0900", "sixth 123"),
            item("2026-10-07T00:00:00.124Z", "first 124"),
            item("2026-10-06T23:59:59.999999999Z", "previous minute"),
            item("not a timestamp", "invalid"),
            item("2026-10-07T00:00:60Z", "invalid leap second"),
            item("2026-10-07T00:00:00.123", "missing zone"),
        ]
        guard let followUp = store.receive(WorkerFeedPayload(entries: entries, hasMore: ["w1": true]), for: first) else {
            return fail("has_more should request the next page")
        }
        _ = store.receive(WorkerFeedPayload(entries: [
            item("2026-10-07T00:00:00.123456789Z", "seventh 123"),
            item("2026-10-07T00:00:00.00001Z", "third second"),
            item("2026-10-07T00:00:00.124999999Z", "second 124"),
        ]), for: followUp)

        let expected = [
            "previous minute", "first second", "second second", "third second", "100", "120",
            "first 123", "second 123", "third 123", "fourth 123", "fifth 123", "sixth 123", "seventh 123",
            "first 124", "second 124",
        ].map { " " + $0 }
        expect(store.lines.map(lastText) == expected, "timestamps should keep millisecond ties in arrival order and skip invalid input, got \(store.lines.map(lastText))")
        expect(store.lines.first?.time == "08:59" && store.lines.last?.time == "09:00", "timestamps should keep their calendar minute across the boundary")
        expect(!store.lastUpdateAppended, "a later batch inserted among existing ties is not an append")
    }

    @Test static func timestampsMatchLegacyFormatterAcrossDatesAndOffsets() throws {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let dates = ["1969-12-31", "2001-01-01", "2026-10-07", "2050-01-01"]
        let fractions = ["", ".000999999", ".001", ".001999999", ".01", ".1", ".10", ".100", ".123000001", ".123999999", ".999999999"]
        let offsets = ["Z", "+09:00", "-04:30"]
        let timestamps = dates.flatMap { date in
            fractions.flatMap { fraction in offsets.map { "\(date)T12:34:56\(fraction)\($0)" } }
        } + [
            "2026-10-07T00:00:00.123000000123Z", // More than Go's nine fractional digits.
            "2026-10-07T00:00:00.123Zsuffix",
            "2026-10-07T09:00:00.123+0900",
            "2026-02-30T12:00:00Z", // The old formatter normalizes invalid dates.
            "2026-10-07T24:00:00Z",
        ]
        let inputs = Array(timestamps.reversed())
        let expected = try inputs.enumerated().map { index, timestamp throws -> (Date, Int, String) in
            guard let date = fractional.date(from: timestamp) ?? plain.date(from: timestamp) else {
                throw TestFailure("legacy formatter rejected fixture \(timestamp)")
            }
            return (date, index, timestamp)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { " " + $0.2 }

        let store = makeStore()
        try feed(store, inputs.map { WorkerFeedEntry(timestamp: $0, workerID: "w1", kind: "say", text: $0) })
        expect(store.lines.map(lastText) == expected, "timestamp ordering and ties should match the legacy formatter across dates and offsets")
    }

    @Test static func lateNarrationSortsBeforeEarlierActionArrival() throws {
        let store = makeStore()
        let first = try open(store)
        let followUp = store.receive(
            WorkerFeedPayload(entries: [
                entry(1, "w1", "action", "Read"),
                entry(3, "w1", "action", "Edit"),
            ], hasMore: ["w1": true]),
            for: first
        )
        expect(followUp != nil, "has_more should request the next page")
        expect(store.lines.count == 1, "adjacent actions should initially collapse into one Cast run")
        _ = try store.receive(
            WorkerFeedPayload(entries: [entry(2, "w1", "say", "Reading the README.")]),
            for: #require(followUp)
        )

        let entries = store.lines
        expect(entries.count == 3, "expected action, say and action rows, got \(entries.count)")
        expect(try entries.at(0).segments.dropFirst().map(\.text) == [" [Read]"], "first action should precede the late say")
        expect(try entries.at(1).segments.last?.text == " Reading the README.", "late say should sort between the already displayed actions")
        expect(try entries.at(2).segments.dropFirst().map(\.text) == [" [Edit]"], "late say should split the Cast run")
    }

    @Test static func lateOtherWorkerEntryDoesNotSplitCastRun() throws {
        let store = makeStore()
        let first = try open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: [
                entry(1, "w1", "action", "Read"),
                entry(3, "w1", "action", "Edit"),
            ], hasMore: ["w1": true]),
            for: first
        ) else {
            return fail("has_more should request the next page")
        }
        expect(store.lines.count == 1, "the first pull should combine adjacent actions")
        let originalID = store.lines.first?.id

        _ = store.receive(WorkerFeedPayload(entries: [entry(2, "w2", "action", "Read")]), for: followUp)

        let entries = store.lines
        expect(entries.count == 2, "a late other-worker entry should follow the existing Cast line, got \(entries.count)")
        expect(entries.first?.id == originalID, "the Cast line should keep its id after a late entry")
        expect(entries.first?.segments.dropFirst().map(\.text) == [" [Read] [Edit]"], "the Cast line should remain folded, got \(entries.first?.segments ?? [])")
        expect(entries.last?.segments.first?.text == "Worker Two:", "the late entry should follow the Cast line")
    }

    @Test static func actionRunClosesWhenAnotherWorkerAddsALine() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "action", "Read"),
            entry(2, "w1", "action", "Edit"),
        ])
        let lines = store.lines
        expect(lines.count == 3, "interleaved workers should produce three Cast lines, got \(lines.count)")
        expect(lines.map { $0.segments.first?.text } == ["Worker One:", "Worker Two:", "Worker One:"], "Cast lines should keep arrival order, got \(lines)")
        expect(lines.map { $0.segments.last?.text } == [" [Bash]", " [Read]", " [Edit]"], "each interleaved action should keep its own Cast line, got \(lines)")
    }

    @Test static func actionRunClosesOnTheSameWorkersNextNonAction() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "say", "done with that"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "action", "Bash"),
        ])
        let lines = store.lines
        expect(lines.count == 3, "a say should close the run and the next action open a new one, got \(lines.count)")
        expect(try lines.at(0).segments.last?.text == " [Bash]", "the closed run keeps its own count")
        expect(try lines.at(2).segments.last?.text == " [Bash](x2)", try "the new run counts only its own calls, got \(lines.at(2).segments)")
    }

    // MARK: - Cast detail

    /// A run shows its newest call's detail: the summary the daemon sends, without its `Word: ` prefix, the same for the
    /// shapes Claude, Codex and Pi write (`cmd/hook.go`).
    @Test static func castDetailIsTheSummaryWithoutItsPrefix() throws {
        let cases: [(harness: String, tool: String, summary: String?, detail: String)] = [
            ("claude", "Bash", "Bash: go test ./...", "go test ./..."),
            ("claude", "Read", "Read: SKILL.md", "SKILL.md"),
            ("claude", "Edit", "Edit: x.swift", "x.swift"),
            ("claude", "Grep", "Search: sortKey", "sortKey"),
            ("claude", "Task", "Agent: find the callers", "find the callers"),
            ("claude", "WebFetch", "WebFetch", ""),
            ("codex", "exec_command", "Bash: git status", "git status"),
            ("codex", "apply_patch", "Edit: ", ""),
            ("codex", "Bash", "Bash:", ""),
            ("codex", "update_plan", "update_plan", ""),
            ("pi", "read", "Read: bar.md", "bar.md"),
            ("pi", "shell", "Bash: echo a: b", "echo a: b"),
            ("pi", "edit", "editing the config", "editing the config"),
            ("pi", "read", "Read", ""),
            ("pi", "custom_tool", "custom_tool", ""),
            ("pi", "bash", "https://example.com/x", "https://example.com/x"),
            ("pi", "bash", "git log --format=%s: all", "git log --format=%s: all"),
            ("older daemon", "Bash", nil, ""),
            ("any", "Bash", "", ""),
        ]
        for item in cases {
            let store = makeStore()
            try feed(store, [action(0, "w1", item.tool, item.summary)])
            let expected = item.detail.isEmpty ? [" [\(item.tool)]"] : [" [\(item.tool)]", " " + item.detail]
            let drawn = try store.lines.at(0).segments.dropFirst().map(\.text)
            expect(drawn == expected, "\(item.harness) \(item.summary ?? "no summary") should read \(expected), got \(drawn)")
        }
    }

    @Test static func aRunShowsItsNewestCallsDetail() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [action(0, "w1", "Bash", "Bash: swift build")]), for: first)
        let id = try store.lines.at(0).id
        _ = store.receive(WorkerFeedPayload(entries: [action(1, "w1", "Read", "Read: /Users/name/notes.md")]), for: first)
        expect(store.lines.map(\.id) == [id], "the run keeps its line")
        expect(
            try segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" [Bash] [Read]", .rarity(.common)),
                WorkerChatSegment(" /Users/name/notes.md", .normal),
            ],
            try "the newest call's detail should follow the tags, got \(segments(store, 0))"
        )
        _ = store.receive(WorkerFeedPayload(entries: [action(2, "w1", "WebFetch", "WebFetch")]), for: first)
        expect(tails(store) == [" [Bash] [Read] [WebFetch]"], "a newest call with no detail shows none, got \(tails(store))")
        expect(try store.lines.at(0).kind == .cast && store.lines.at(0).kind.compactLimit == 1, "a run is one line in the compact view")

        let home = WorkerChatStore(calendar: calendar, homeDirectory: "/Users/name")
        try feed(home, [action(0, "w1", "Bash", "Bash: ls /Users/name/code")])
        expect(tails(home) == [" [Bash] ls ~/code"], "the detail takes the home abbreviation, got \(tails(home))")
    }

    // MARK: - Done

    /// A Done takes the closing words straight before it, and notes the turn's time from its Working status. The line keeps
    /// the words' id, time and place, files under Status and is cut as speech is.
    @Test static func doneTakesTheClosingWordsAndTheTurnsTime() throws {
        for kind in ["say", "message"] {
            let store = makeStore()
            try feed(store, [
                entry(0, "w1", "status", "working"),
                entry(400, "w1", kind, "  The draft PR is open.  "),
                entry(420, "w1", "status", "done"),
            ])
            expect(tails(store) == [" [Awoken]", " [Rest] 7m00s · The draft PR is open."], "\(kind): got \(tails(store))")
            expect(
                try segments(store, 1) == [
                    WorkerChatSegment("Worker One:", .name),
                    WorkerChatSegment(" [Rest]", .done),
                    WorkerChatSegment(" 7m00s", .muted),
                    WorkerChatSegment(" ·", .muted),
                    WorkerChatSegment(" The draft PR is open.", .normal),
                ],
                try "folded Done mismatch: \(segments(store, 1))"
            )
            let line = try store.lines.at(1)
            expect(line.id == "e1" && line.time == "09:06", "the line keeps the words' id and time, got \(line.id) at \(line.time)")
            expect(line.action == .status && line.kind == .speech && line.kind.compactLimit == 2, "it files under Status and is cut like speech")
        }
    }

    /// The turn starts at the worker's latest Working, folded into its orders or not. Each part of the line is left out
    /// when there is nothing for it.
    @Test static func doneLeavesOutWhatItDoesNotHave() throws {
        func done(_ entries: [WorkerFeedEntry]) throws -> String? {
            let store = makeStore()
            try feed(store, entries + [entry(100, "w1", "status", "done")])
            return tails(store).last
        }
        expect(try done([entry(0, "w1", "instructions", "Go."), entry(10, "w1", "status", "working"), entry(20, "w1", "say", "Finished.")]) == " [Rest] 1m30s · Finished.", "a Working folded into its orders still starts the turn")
        expect(try done([entry(0, "w1", "status", "working"), entry(50, "w1", "status", "working")]) == " [Rest] 50s", "the latest Working starts the turn, and with no words the line ends at the time")
        expect(try done([entry(20, "w1", "say", "Finished.")]) == " [Rest] Finished.", "with no turn start the note and its separator are left out")
        expect(try done([]) == " [Rest]", "with neither the tag stands alone")
        expect(try done([entry(0, "w2", "status", "working")]) == " [Rest]", "another worker's Working is not this turn's start")
    }

    /// Only the record directly before the Done folds, and only words: a report, a thinking block or a tool call stays its
    /// own line. Another worker's records in between do not matter.
    @Test static func doneTakesOnlyTheRecordDirectlyBefore() throws {
        let report = makeStore()
        try feed(report, [
            entry(0, "w1", "report", "Tests pass."),
            entry(1, "w1", "say", "Sent the report."),
            entry(2, "w2", "say", "Unrelated."),
            entry(3, "w2", "action", "Read"),
            entry(4, "w1", "status", "done"),
        ])
        expect(tails(report) == [" [Tidings] Tests pass.", " [Rest] Sent the report.", " Unrelated.", " [Read]"], "got \(tails(report))")

        for (kind, text) in [("report", "Tests pass."), ("thinking", "Hm."), ("action", "Bash")] {
            let store = makeStore()
            try feed(store, [entry(0, "w1", "say", "Earlier."), entry(1, "w1", kind, text), entry(2, "w1", "status", "done")])
            expect(store.lines.count == 3, "a \(kind) before the Done should keep every line, got \(tails(store))")
            expect(tails(store).last == " [Rest]", "and leave the Done bare, got \(tails(store))")
        }

        let twice = makeStore()
        try feed(twice, [entry(0, "w1", "say", "Done."), entry(1, "w1", "status", "done"), entry(2, "w1", "status", "done")])
        expect(tails(twice) == [" [Rest] Done.", " [Rest]"], "words are taken once, got \(tails(twice))")
    }

    /// The fold is decided before the filter: a Status-only filter still draws the closing words, a Message-only one hides
    /// the line with them, and neither a hidden record nor the worker tab changes the turn's time.
    @Test static func theDoneFoldHoldsUnderEveryFilter() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "status", "working"),
            entry(1, "w1", "action", "Bash"),
            entry(60, "w1", "say", "All in."),
            entry(61, "w1", "status", "done"),
        ])
        let row = { try #require(WorkerLogAction.allCases.firstIndex(of: $0)) }
        try store.toggleAction(at: row(.status))
        expect(tails(store) == [" [Awoken]", " [Rest] 1m01s · All in."], "Status alone should keep the words, got \(tails(store))")
        try store.toggleAction(at: row(.status))
        try store.toggleAction(at: row(.message))
        expect(store.lines.isEmpty, "the folded line files under Status, so Message alone hides it, got \(tails(store))")
        try store.toggleAction(at: row(.message))
        store.selectWorker("w1")
        expect(store.lines.last?.segments.map(\.text).joined() == "[Rest] 1m01s · All in.", "the worker's tab reads the same, got \(store.lines.last?.segments ?? [])")
    }

    /// A Done arriving after its words are on screen turns their line into the Done line, which keeps its id.
    @Test static func aLateDoneFoldsIntoTheLineOnScreen() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "All in.")]), for: first)
        let id = try store.lines.at(0).id
        store.toggleLineOpen(id)
        _ = store.receive(WorkerFeedPayload(entries: [entry(5, "w1", "status", "done")]), for: first)
        expect(store.lines.map(\.id) == [id] && tails(store) == [" [Rest] All in."], "got \(tails(store))")
        expect(!store.lastUpdateAppended && store.openedLineIDs == [id], "the line changes in place and stays open")
    }

    /// The Dashboard builds a worker's lines from its newest records, and a turn longer than that keeps its time; a
    /// filter that hides the Working keeps it too.
    @Test static func recentLinesKeepTheTurnTimeOfALongTurn() throws {
        let store = makeStore()
        let calls = (1...(WorkerChatStore.recentRecordLimit + 5)).map { entry(TimeInterval($0), "w1", "action", "Bash") }
        try feed(store, [entry(0, "w1", "status", "working"), entry(0, "w1", "summon", "Explore")] + calls
            + [entry(100, "w1", "dismiss", "Explore"), entry(119, "w1", "say", "All in."), entry(120, "w1", "status", "done")])
        let recent = store.recentLines(forWorker: "w1", limit: 4)
        expect(recent.last?.segments.map(\.text).joined() == "[Rest] 2m00s · All in.", "got \(recent.last?.segments ?? [])")
        expect(!recent.contains { $0.segments.first?.text == "[Banish]" }, "a sub-agent summoned before the window is not dismissed in it, got \(recent.map(\.segments))")
        let status = store.recentLines(forWorker: "w1", limit: 4, excluding: [.cast, .message, .thinking])
        expect(status.map { $0.segments.map(\.text).joined() } == ["[Awoken]", "[Rest] 2m00s · All in."], "got \(status.map(\.segments))")
    }

    /// A trim that drops a turn's Working takes the time off its Done in the same update, so the next arrival only appends.
    @Test static func aTrimmedTurnStartLeavesTheDoneInTheSameUpdate() throws {
        let store = makeStore()
        let first = try open(store)
        let filler = { (from: Int, count: Int) in (from..<(from + count)).map { entry(TimeInterval($0), "w2", "say", "line \($0)") } }
        let turn = [entry(0, "w1", "status", "working")] + filler(1, WorkerChatStore.maxLines - WorkerChatStore.trimTarget + 1)
            + [entry(80, "w1", "say", "All in."), entry(81, "w1", "status", "done")]
        _ = store.receive(WorkerFeedPayload(entries: turn + filler(100, WorkerChatStore.trimTarget - 1)), for: first)
        expect(store.lines.count == WorkerChatStore.trimTarget, "the overflow should trim, got \(store.lines.count)")
        expect(tails(store).first == " [Rest] All in.", "the Done should lose the trimmed turn start at once, got \(tails(store).prefix(2))")
        _ = store.receive(WorkerFeedPayload(entries: [entry(400, "w2", "say", "next")]), for: first)
        expect(store.lastUpdateAppended, "the next arrival should only append")
    }

    // MARK: - Times

    @Test static func lineTimesFollowTheClockMinute() throws {
        let store = makeStore()
        try feed(store, [
            entry(0, "w1", "say", "a"),
            entry(30, "w1", "say", "b"),
            entry(60, "w1", "say", "c"),
            entry(119, "w1", "say", "d"),
            entry(120 + 20 * 60, "w1", "say", "e"),
        ])
        expect(store.lines.map(\.time) == ["09:00", "09:00", "09:01", "09:01", "09:22"], "line time mismatch: \(store.lines.map(\.time))")

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let utcStore = WorkerChatStore(calendar: utc)
        try feed(utcStore, [entry(0, "w1", "say", "a"), entry(59, "w1", "say", "b"), entry(60, "w1", "say", "c")])
        expect(utcStore.lines.map(\.time) == ["00:00", "00:00", "00:01"], "UTC line times were \(utcStore.lines.map(\.time))")
    }

    // MARK: - Pulling

    @Test static func cursorsRoundTripUnchanged() throws {
        let store = makeStore()
        let first = try open(store)
        expect(first.cursors.isEmpty, "the first pull starts without cursors")
        let cursor = WorkerFeedCursor(offset: 128, fileID: "1:42")
        _ = store.receive(WorkerFeedPayload(entries: [], cursors: ["w1": cursor]), for: first)
        var changed = group()
        changed[1].lastChatAt = base(1)
        let next = store.sync(selectedSessionID: "m", sessions: changed, isVisible: true)
        expect(next?.cursors == ["w1": cursor], "the backend's cursors should come back unchanged, got \(String(describing: next?.cursors))")

        let object = next?.jsonObject(id: "req") ?? [:]
        let data = object["data"] as? [String: Any]
        let cursors = data?["cursors"] as? [String: [String: Any]]
        expect(object["method"] as? String == "worker_feed", "method should be worker_feed")
        expect(data?["master_id"] as? String == "m", "master_id should be the attached master")
        expect(data?["visible_worker_ids"] as? [String] == ["w1", "w2"], "the feed request should identify workers using the visible history budget")
        expect(cursors?["w1"]?["offset"] as? Int64 == 128, "cursor offset should be sent as is")
        expect(cursors?["w1"]?["file_id"] as? String == "1:42", "cursor file_id should be sent as is")
    }

    /// Every pull asks for thinking, and the thinking log's cursors come back apart from the state log's.
    @Test static func thinkingCursorsRoundTripAndEveryPullAsksForThinking() throws {
        let store = makeStore()
        let first = try open(store)
        let firstData = first.jsonObject(id: "req")["data"] as? [String: Any]
        expect(firstData?["include_thinking"] as? Bool == true, "the first pull should ask for thinking")
        expect((firstData?["thinking_cursors"] as? [String: Any])?.isEmpty == true, "the first pull starts without thinking cursors, got \(String(describing: firstData?["thinking_cursors"]))")
        expect(first.thinkingCursors.isEmpty, "the request should hold no thinking cursor yet")

        let stateCursor = WorkerFeedCursor(offset: 128, fileID: "1:42")
        let thinkingCursor = WorkerFeedCursor(offset: 64, fileID: "1:43")
        _ = store.receive(WorkerFeedPayload(entries: [], cursors: ["w1": stateCursor], thinkingCursors: ["w1": thinkingCursor]), for: first)
        var changed = group()
        changed[1].lastChatAt = base(1)
        guard let next = store.sync(selectedSessionID: "m", sessions: changed, isVisible: true) else {
            return fail("a changed worker should produce the next pull")
        }
        expect(next.cursors == ["w1": stateCursor] && next.thinkingCursors == ["w1": thinkingCursor], "each log's cursor should come back on its own, got \(next.cursors) and \(next.thinkingCursors)")
        let data = next.jsonObject(id: "req")["data"] as? [String: Any]
        let thinking = data?["thinking_cursors"] as? [String: [String: Any]]
        expect(data?["include_thinking"] as? Bool == true, "every pull should ask for thinking")
        expect(thinking?["w1"]?["offset"] as? Int64 == 64 && thinking?["w1"]?["file_id"] as? String == "1:43", "the thinking cursor should be sent as is, got \(String(describing: thinking))")
        let state = data?["cursors"] as? [String: [String: Any]]
        expect(state?["w1"]?["offset"] as? Int64 == 128, "and the state cursor should not be replaced by it, got \(String(describing: state))")
    }

    /// A worker added while a pull is in flight was read under the hidden budget, and the hidden cap was reached, so it is read again: its thinking cursors go
    /// with its state cursor and thinking is read again with its history. The workers already visible keep their cursors,
    /// and the reread's cursors are kept. Another master starts with none.
    @Test static func thinkingCursorsFollowAWorkerThroughARereadAndAMasterSwitch() throws {
        let store = makeStore()
        let first = try open(store)
        var expanded = group()
        expanded.append(TrackerSession(id: "w3", title: "Worker Three", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"))
        expect(store.sync(selectedSessionID: "m", sessions: expanded, isVisible: true) == nil, "an added worker should wait for the current pull to finish")

        let w1State = WorkerFeedCursor(offset: 10, fileID: "w1-file")
        let w1Thinking = WorkerFeedCursor(offset: 20, fileID: "w1-thinking")
        let retry = store.receive(
            WorkerFeedPayload(
                entries: [entry(1, "w1", "thinking", "kept")] + (0..<150).map { entry(2, "w3", "thinking", "stale hidden thinking \($0)") },
                cursors: ["w1": w1State, "w3": WorkerFeedCursor(offset: 5, fileID: "w3-file")],
                thinkingCursors: ["w1": w1Thinking, "w3": WorkerFeedCursor(offset: 6, fileID: "w3-thinking")]
            ),
            for: first
        )
        expect(retry != nil, "the added worker should be read again with the visible budget")
        expect(retry?.thinkingCursors == ["w1": w1Thinking], "the retry should keep the visible worker's thinking cursor and read the added worker's thinking again, got \(String(describing: retry?.thinkingCursors))")
        expect(retry?.cursors == ["w1": w1State], "along with its state log, got \(String(describing: retry?.cursors))")
        expect(store.lines.map { $0.segments.last?.text } == [" kept"], "the first response's thinking should be kept for the visible worker only, got \(store.lines.map { $0.segments.last?.text })")

        let w3Thinking = WorkerFeedCursor(offset: 6, fileID: "w3-thinking")
        let complete = try store.receive(
            WorkerFeedPayload(
                entries: [entry(2, "w3", "thinking", "visible thinking")],
                cursors: ["w1": w1State, "w3": WorkerFeedCursor(offset: 5, fileID: "w3-file")],
                thinkingCursors: ["w1": w1Thinking, "w3": w3Thinking]
            ),
            for: #require(retry)
        )
        expect(complete == nil, "a complete reread should not queue another request")
        expect(store.lines.map { $0.segments.last?.text } == [" kept", " visible thinking"], "the reread should show each worker's thinking once, got \(store.lines.map { $0.segments.last?.text })")
        var changed = expanded
        changed[1].lastChatAt = base(5)
        let next = store.sync(selectedSessionID: "m", sessions: changed, isVisible: true)
        expect(next?.thinkingCursors == ["w1": w1Thinking, "w3": w3Thinking], "the next pull should send the reread's thinking cursors, got \(String(describing: next?.thinkingCursors))")
        let other = [
            TrackerSession(id: "m2", title: "Master Two", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "Other One", repoName: "Repo", agent: "claude", role: "worker", parentID: "m2"),
        ]
        let switched = store.sync(selectedSessionID: "m2", sessions: other, isVisible: true)
        expect(switched?.thinkingCursors.isEmpty == true, "another master should start without thinking cursors, got \(String(describing: switched?.thinkingCursors))")
    }

    @Test static func newlyVisibleWorkerGetsAnInitialReadWithTheVisibleBudget() throws {
        let store = makeStore()
        let first = try open(store)
        var expanded = group()
        expanded.append(TrackerSession(id: "w3", title: "Worker Three", repoName: "Repo", agent: "codex", role: "worker", parentID: "m"))
        expect(store.sync(selectedSessionID: "m", sessions: expanded, isVisible: true) == nil, "an added worker should wait for the current pull to finish")

        let w1Cursor = WorkerFeedCursor(offset: 10, fileID: "w1-file")
        let w2Cursor = WorkerFeedCursor(offset: 15, fileID: "w2-file")
        let staleHiddenCursor = WorkerFeedCursor(offset: 20, fileID: "w3-file")
        let retry = store.receive(
            WorkerFeedPayload(
                entries: [entry(1, "w1", "say", "kept")] + (0..<150).map { entry(2, "w3", "say", "stale hidden entry \($0)") },
                cursors: ["w1": w1Cursor, "w2": w2Cursor, "w3": staleHiddenCursor],
                hasMore: ["w3": true]
            ),
            for: first
        )

        expect(retry != nil, "an added worker should trigger a follow-up read")
        expect(retry?.visibleWorkerIDs == ["w1", "w2", "w3"], "the follow-up should use the updated visible worker set")
        expect(retry?.cursors == ["w1": w1Cursor, "w2": w2Cursor], "only the worker read under the hidden budget should be read again, got \(String(describing: retry?.cursors))")
        expect(store.lines.map { $0.segments.last?.text } == [" kept"], "the visible workers' first results should stay and the added worker's hidden-budget result should go")

        let complete = try store.receive(
            WorkerFeedPayload(
                entries: [entry(2, "w3", "say", "visible report")],
                cursors: ["w1": w1Cursor, "w2": w2Cursor, "w3": staleHiddenCursor]
            ),
            for: #require(retry)
        )
        expect(complete == nil, "a complete reread should not queue another request")
        expect(store.lines.contains { $0.segments.last?.text == " kept" }, "the existing visible workers' history should be retained")
        expect(store.lines.contains { $0.segments.last?.text == " visible report" }, "the new visible worker's initial history should be shown after rereading")
    }

    @Test static func readdedWorkerKeepsHistoryDuringAnIncrementalPull() throws {
        let store = makeStore()
        let initial = try open(store)
        let before = WorkerFeedCursor(offset: 10, fileID: "w2-before")
        _ = store.receive(
            WorkerFeedPayload(entries: [entry(0, "w2", "report", "retained report")], cursors: ["w1": WorkerFeedCursor(offset: 5, fileID: "w1-file"), "w2": before]),
            for: initial
        )
        expect(store.lines.filter { $0.workerID == "w2" && $0.action == .status }.count == 1, "the initial report should be retained")

        let absentGroup = group().filter { $0.id != "w2" }
        let incremental = store.sync(selectedSessionID: "m", sessions: absentGroup, isVisible: true)
        expect(incremental?.cursors["w2"] == before, "the absent worker's incremental request should keep its file cursor")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "reappearing during a pull should wait for its response")

        let after = WorkerFeedCursor(offset: 20, fileID: "w2-before")
        let followUp = try store.receive(
            WorkerFeedPayload(entries: [entry(2, "w2", "report", "incremental report")], cursors: ["w2": after]),
            for: #require(incremental)
        )
        let reports = store.lines.filter { $0.workerID == "w2" && $0.action == .status }
        expect(reports.count == 2, "the readded worker should keep its retained report and apply the incremental report")
        expect(followUp?.cursors["w2"] == after, "the follow-up should carry the advanced cursor without a tail reread")
    }

    @Test static func hasMoreRepullsImmediately() throws {
        let store = makeStore()
        let first = try open(store)
        let second = store.receive(
            WorkerFeedPayload(cursors: ["w1": WorkerFeedCursor(offset: 10, fileID: "a")], hasMore: ["w1": true, "w2": false]),
            for: first
        )
        expect(second != nil, "has_more should pull again straight away")
        expect(second?.cursors["w1"]?.offset == 10, "the re-pull should carry the new cursor")
        let third = try store.receive(WorkerFeedPayload(cursors: ["w1": WorkerFeedCursor(offset: 20, fileID: "a")], hasMore: ["w1": false]), for: #require(second))
        expect(third == nil, "no has_more means no further pull")
    }

    @Test static func toolOnlyTrackerChangesDoNotPull() throws {
        let store = makeStore()
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: false) == nil, "a closed dock should not pull")
        let first = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true)
        expect(first != nil, "opening the dock should pull")
        _ = try store.receive(WorkerFeedPayload(), for: #require(first))
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "an unchanged tracker should not pull")
        var toolChange = group(snippet: "Bash: ls")
        toolChange[1].state = "working"
        toolChange[1].lifecycle = "active"
        toolChange[1].lastKind = "PreToolUse"
        expect(store.sync(selectedSessionID: "m", sessions: toolChange, isVisible: true) == nil, "tool-only tracker changes should not pull chat")
        var chatChange = toolChange
        chatChange[1].lastChatAt = base(1)
        expect(store.sync(selectedSessionID: "m", sessions: chatChange, isVisible: true) != nil, "new chat should still pull")
    }

    @Test static func lastChatTimestampChangeTriggersPull() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(), for: first)
        var updated = group()
        updated[1].lastChatAt = base(1)
        expect(store.sync(selectedSessionID: "m", sessions: updated, isVisible: true) != nil, "new worker chat should trigger a pull")
    }

    @Test static func changeDuringAPullIsPickedUpByTheNextOne() throws {
        let store = makeStore()
        let first = try open(store)
        var changed = group(snippet: "changed")
        changed[1].lastChatAt = base(1)
        expect(store.sync(selectedSessionID: "m", sessions: changed, isVisible: true) == nil, "only one pull should be in flight")
        let followUp = store.receive(WorkerFeedPayload(), for: first)
        expect(followUp != nil, "the change seen mid-pull should trigger a follow-up")
    }

    @Test static func failedPullRetriesOnNextSync() throws {
        let store = makeStore()
        let first = try open(store)
        store.fail(first)
        let retry = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true)
        expect(retry != nil, "a failed pull should retry on the next sync")
    }

    /// An empty reply has nothing yet; a worker tab that hides every line the feed has is a no-match.
    @Test static func emptyReasonSaysWhetherTheTabHidLines() throws {
        let whole = makeStore()
        _ = try whole.receive(WorkerFeedPayload(), for: open(whole))
        expect(whole.emptyReason == .nothingYet, "an empty whole reply has nothing yet")

        let tabbed = makeStore()
        try feed(tabbed, [entry(0, "w1", "say", "hello")])
        tabbed.selectWorker("w2")
        expect(tabbed.isKnownEmpty && tabbed.emptyReason == .noMatch, "a tab that hides every line is a no-match")
        tabbed.selectWorker(nil)
        expect(!tabbed.isKnownEmpty, "back on All the line shows again")
    }

    /// The dock's empty icon means "read, and nothing there": never while the first read is pending, failed or partial, and
    /// not again after a switch until the new master's own first read comes back.
    @Test static func emptyStateWaitsForTheFirstWholeRead() throws {
        let store = makeStore()
        expect(!store.isKnownEmpty, "a store with no master has read nothing")
        let first = try open(store)
        expect(store.isAttached && !store.isKnownEmpty, "attached with the first read pending is blank, not empty")
        _ = store.receive(WorkerFeedPayload(), for: first)
        expect(store.isKnownEmpty, "an empty whole reply should show the empty state")
        let live = makeStore()
        try feed(live, [entry(0, "w1", "say", "hello")])
        expect(!live.isKnownEmpty && live.lines.count == 1, "a feed with lines is not empty")

        let otherMaster = [
            TrackerSession(id: "m2", title: "Other", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "X", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
        ]
        let second = try #require(store.sync(selectedSessionID: "m2", sessions: otherMaster, isVisible: true))
        expect(!store.isKnownEmpty, "switching master clears the feed and must not flash the empty state before its reply")
        _ = store.receive(WorkerFeedPayload(), for: first)
        expect(!store.isKnownEmpty, "a late reply for the old master changes nothing")
        _ = store.receive(WorkerFeedPayload(), for: second)
        expect(store.isKnownEmpty, "the new master's empty reply shows the empty state")

        let failing = makeStore()
        let attempt = try open(failing)
        failing.fail(attempt)
        expect(!failing.isKnownEmpty, "a failed first read leaves the chat blank")
        let retry = try #require(failing.sync(selectedSessionID: "m", sessions: group(), isVisible: true))
        expect(!failing.isKnownEmpty, "and so does its retry while pending")
        _ = failing.receive(WorkerFeedPayload(), for: retry)
        expect(failing.isKnownEmpty, "the retry's empty reply shows the empty state")

        let partial = makeStore()
        let unreadable = try partial.receive(WorkerFeedPayload(errors: ["w2": "permission denied"]), for: open(partial))
        expect(unreadable == nil && !partial.isKnownEmpty, "a reply with an unreadable log may be hiding lines: blank")
        expect(partial.readNotice == "Couldn't read Worker Two's activity", "the notice says what failed, got \(String(describing: partial.readNotice))")
        let more = makeStore()
        let followUp = try more.receive(WorkerFeedPayload(hasMore: ["w1": true]), for: open(more))
        expect(followUp != nil && !more.isKnownEmpty, "a reply with more to read is not the whole read")
        _ = try more.receive(WorkerFeedPayload(), for: #require(followUp))
        expect(more.isKnownEmpty, "the last page, empty, shows the empty state")
    }

    // MARK: - Attach

    @Test static func attachChangeResetsTheFeed() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "hello")],
                cursors: ["w1": WorkerFeedCursor(offset: 5, fileID: "a")]
            ),
            for: first
        )
        expect(store.lines.count == 1, "one say line expected, got \(store.lines.count)")

        let otherMaster = [
            TrackerSession(id: "m2", title: "Other", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "X", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
        ]
        let request = store.sync(selectedSessionID: "m2", sessions: otherMaster, isVisible: true)
        expect(store.lines.isEmpty, "switching master should clear the feed")
        expect(request?.masterID == "m2", "the new pull should target the new master")
        expect(request?.cursors.isEmpty == true, "the new pull should start without the old cursors")

        let stale = store.receive(
            WorkerFeedPayload(entries: [entry(1, "w1", "say", "late")], cursors: ["w1": WorkerFeedCursor(offset: 9, fileID: "a")]),
            for: first
        )
        expect(stale == nil && store.lines.isEmpty, "a response for the old master should be dropped")
    }

    @Test static func hiddenAttachmentChangesResetWhenReopened() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "hello")]), for: first)
        expect(store.lines.count == 1, "the current feed should be visible before hiding")
        expect(store.sync(selectedSessionID: "m2", sessions: [], isVisible: false) == nil, "a hidden dock should not pull")
        expect(store.lines.count == 1, "a hidden selection change should wait to reset the visible feed")

        let otherMaster = [
            TrackerSession(id: "m2", title: "Other", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "X", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
        ]
        let request = store.sync(selectedSessionID: "m2", sessions: otherMaster, isVisible: true)
        expect(request?.masterID == "m2" && store.lines.isEmpty, "opening on another master should reset and pull its feed")
    }

    @Test static func nonMasterRolesDoNotPull() {
        for role in ["worker", "tmux", "orphan", "future-role"] {
            let store = makeStore()
            let sessions = [
                TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master"),
                TrackerSession(id: "selected", title: "Selected", repoName: "Repo", role: role, parentID: "m"),
                TrackerSession(id: "w1", title: "Sibling", repoName: "Repo", role: "worker", parentID: "m"),
            ]
            let request = store.sync(selectedSessionID: "selected", sessions: sessions, isVisible: true)
            expect(request == nil, "a selected \(role) session should not pull worker chat")
            expect(!store.isAttached && store.lines.isEmpty && store.readNotice == nil, "a selected \(role) session should have no feed state")
        }
    }

    @Test static func unreadableWorkerShowsANoticeAndRetries() throws {
        let store = makeStore()
        let request = try open(store)
        let followUp = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "hi")],
                cursors: ["w1": WorkerFeedCursor(offset: 3, fileID: "a")],
                errors: ["w2": "permission denied"]
            ),
            for: request
        )
        expect(followUp == nil, "an error alone should not re-pull straight away")
        expect(store.lines.count == 1, "the readable worker's entries should still show")
        expect(store.readNotice == "Couldn't read Worker Two's activity", "notice mismatch: \(String(describing: store.readNotice))")

        let retry = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true)
        expect(retry != nil, "the next sync should re-pull while a worker is in error, even with no change")
        _ = try store.receive(WorkerFeedPayload(), for: #require(retry))
        expect(store.readNotice == nil, "a clean pull should clear the notice")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "no error and no change should not pull")
    }

    @Test static func manyUnreadableWorkersShareOneBoundedNotice() throws {
        func sameTitled(_ ids: [String]) -> [TrackerSession] {
            [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
                + ids.map { TrackerSession(id: $0, title: "Same", repoName: "Repo", agent: "codex", role: "worker", parentID: "m") }
        }
        let store = makeStore()
        let request = try #require(store.sync(selectedSessionID: "m", sessions: sameTitled(["a", "b"]), isVisible: true))
        _ = store.receive(WorkerFeedPayload(errors: ["a": "denied", "b": "denied"]), for: request)
        expect(store.readNotice == "Couldn't read activity for Same, Same", "two same-titled workers should both be named, got \(String(describing: store.readNotice))")

        let more = try #require(store.sync(selectedSessionID: "m", sessions: sameTitled(["a", "b", "c", "d", "e"]), isVisible: true))
        _ = store.receive(WorkerFeedPayload(errors: ["a": "x", "b": "x", "c": "x", "d": "x", "e": "x"]), for: more)
        expect(store.readNotice == "Couldn't read activity for Same, Same (+3)", "extra workers should be counted, got \(String(describing: store.readNotice))")
    }

    @Test static func removedWorkerHidesItsChatLines() throws {
        let store = makeStore()
        let first = try open(store)
        let w1Cursor = WorkerFeedCursor(offset: 3, fileID: "w1-file")
        let w2Cursor = WorkerFeedCursor(offset: 5, fileID: "w2-file")
        _ = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "leaving"), entry(1, "w2", "say", "staying")],
                cursors: ["w1": w1Cursor, "w2": w2Cursor],
                errors: ["w1": "permission denied"]
            ),
            for: first
        )
        let w2LinesBefore = store.lines.filter { $0.agent == "claude" }.map { $0.segments }
        expect(store.readNotice == "Couldn't read Worker One's activity", "the unreadable worker should have a notice before removal")

        let remainingGroup = group().filter { $0.id != "w1" }
        let next = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        let w2LinesAfter = store.lines.filter { $0.agent == "claude" }.map { $0.segments }
        expect(!store.lines.contains { $0.segments.first?.text == "Worker One:" }, "removed worker lines should disappear")
        expect(w2LinesAfter == w2LinesBefore && w2LinesAfter.count == 1, "remaining worker lines should be unchanged")
        expect(next?.cursors == ["w1": w1Cursor, "w2": w2Cursor], "the hidden worker cursor should be retained, got \(String(describing: next?.cursors))")
        expect(store.readNotice == nil, "removed worker read errors should disappear")
    }

    /// A worker read as visible keeps its first result when it leaves the set before the response: the client trims it to
    /// the hidden cap, and nothing is read again.
    @Test static func removedWorkerDuringInitialPullKeepsTheRemainingResults() throws {
        let store = makeStore()
        let first = try open(store)
        let remainingGroup = group().filter { $0.id != "w1" }
        let current = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        expect(current == nil, "membership changes should not issue another request while a pull is in flight")

        let w1Cursor = WorkerFeedCursor(offset: 50, fileID: "w1-file")
        let w2Cursor = WorkerFeedCursor(offset: 10, fileID: "w2-file")
        let displacedEntries = (0..<WorkerChatStore.maxRecords).map { entry(TimeInterval($0 + 1), "w1", "say", "newer \($0)") }
        let followUp = store.receive(
            WorkerFeedPayload(
                entries: displacedEntries + [entry(0, "w2", "report", "remaining visible report")],
                cursors: ["w1": w1Cursor, "w2": w2Cursor],
                hasMore: ["w1": true],
                errors: ["w1": "permission denied"]
            ),
            for: first
        )

        expect(followUp?.cursors == ["w1": w1Cursor, "w2": w2Cursor], "the first results should be kept, so the has_more pull continues from their cursors, got \(String(describing: followUp?.cursors))")
        expect(followUp?.visibleWorkerIDs == ["w2"], "the follow-up should use the remaining visible worker set")
        expect(store.lines.contains { $0.workerID == "w2" && $0.action == .status }, "the remaining worker's report should show without a reread")
        expect(!store.lines.contains { $0.workerID == "w1" }, "the removed worker's lines should be hidden")
        expect(store.readNotice == nil, "removed worker read errors should be dropped")
    }

    @Test static func membershipChangesWhilePullingDoNotQueueRequests() throws {
        let store = makeStore()
        let first = try open(store)
        let remainingGroup = group().filter { $0.id != "w1" }
        expect(store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true) == nil, "removing a worker should keep the current pull in flight")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "re-adding a worker should not queue another pull")
        expect(store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true) == nil, "repeated membership changes should not queue pulls")

        let w1Cursor = WorkerFeedCursor(offset: 9, fileID: "w1-file")
        let w2Cursor = WorkerFeedCursor(offset: 10, fileID: "w2-file")
        let followUp = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "removed"), entry(1, "w2", "say", "kept")],
                cursors: ["w1": w1Cursor, "w2": w2Cursor],
                errors: ["w1": "permission denied"]
            ),
            for: first
        )
        expect(followUp?.cursors == ["w1": w1Cursor, "w2": w2Cursor], "the pull wanted by the membership changes should continue from the first results, not reread them, got \(String(describing: followUp?.cursors))")
        expect(followUp.flatMap { store.receive(WorkerFeedPayload(cursors: ["w1": w1Cursor, "w2": w2Cursor], errors: ["w1": "permission denied"]), for: $0) } == nil, "a hidden worker's error should not retry")
        expect(!store.lines.contains { $0.segments.first?.text == "Worker One:" }, "the final group should not show the removed worker")
        expect(store.lines.contains { $0.segments.last?.text == " kept" }, "the remaining worker should show its first result")
        expect(store.readNotice == nil, "the removed worker error should stay hidden")
        expect(store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true) == nil, "a hidden worker error should not trigger retries")
    }

    @Test static func departedReadErrorsStayHiddenUntilReadded() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(errors: ["w1": "permission denied"]), for: first)
        expect(store.readNotice == "Couldn't read Worker One's activity", "current worker errors should be shown")

        let remainingGroup = group().filter { $0.id != "w1" }
        let next = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        expect(next != nil && store.readNotice == nil, "a departed worker's error should be hidden")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "re-adding should keep the in-flight request")
        expect(store.readNotice == "Couldn't read Worker One's activity", "the cached error should return when the worker rejoins")
    }

    @Test static func removeAndReAddDuringPullKeepsHistory() throws {
        let store = makeStore()
        let first = try open(store)
        // B's run fits what a hidden worker keeps (`trimTarget`), so all of it should come back.
        let hiddenRun = WorkerChatStore.trimTarget
        let initialEntries = (0..<100).map { _ in entry(0, "w1", "action", "Bash") }
            + (0..<hiddenRun).map { _ in entry(0, "w2", "action", "Read") }
        _ = store.receive(WorkerFeedPayload(entries: initialEntries), for: first)

        let remainingGroup = group().filter { $0.id != "w2" }
        let pull = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        expect(pull != nil, "removing a worker should request the current group")
        let additions = (0..<100).map { _ in entry(1, "w1", "action", "Bash") }
        let pending = try store.receive(WorkerFeedPayload(entries: additions, hasMore: ["w1": true]), for: #require(pull))
        let aLines = store.lines.filter { $0.agent == "codex" }
        expect(try aLines.count == 1 && aLines.at(0).segments.last?.text == " [Bash](x200)", "visible worker history should keep all 200 actions")
        expect(pending != nil, "has_more should leave one pull in flight")

        var rejoinedGroup = group()
        rejoinedGroup[2].title = ""
        expect(store.sync(selectedSessionID: "m", sessions: rejoinedGroup, isVisible: true) == nil, "re-adding should keep the existing pull")
        let bLines = store.lines.filter { $0.agent == "claude" }
        expect(try bLines.count == 1 && bLines.at(0).segments.last?.text == " [Read](x\(hiddenRun))", "re-adding B should restore its retained hidden history")
        expect(try bLines.at(0).segments.first?.text == "Worker Two:", "the cached feed name should survive the omission")
    }

    @Test static func shellIsUnattached() {
        let store = makeStore()
        let shell = [TrackerSession(id: "s", title: "Shell", repoName: "Repo", agent: "shell", role: "shell")]
        expect(store.sync(selectedSessionID: "s", sessions: shell, isVisible: true) == nil, "shell has nothing to pull")
        expect(!store.isAttached && store.lines.isEmpty, "shell should be unattached and empty")
        expect(store.sync(selectedSessionID: nil, sessions: shell, isVisible: true) == nil, "no selection has nothing to pull")
        expect(!store.isAttached, "no selection is unattached")
    }

    // MARK: - History

    @Test static func historyIsBounded() throws {
        let store = makeStore()
        let first = try open(store)
        let entries = (0..<(WorkerChatStore.maxLines + 100)).map { entry(TimeInterval($0), "w1", "say", "line \($0)") }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: first)
        expect(store.lines.count == WorkerChatStore.trimTarget, "an overflowing history should trim to \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        expect(store.trimCount == 1, "one overflowing payload should trim once, got \(store.trimCount)")
        expect(store.lines.first.map(lastText) == " line \(WorkerChatStore.maxLines + 100 - WorkerChatStore.trimTarget)", "the kept lines should start at the oldest of the newest \(WorkerChatStore.trimTarget), got \(store.lines.first.map(lastText) ?? "")")
        expect(store.lines.last.map(lastText) == " line \(WorkerChatStore.maxLines + 99)", "the newest line should be kept")
        expect(!store.lines.contains { lastText($0) == " line 0" }, "the oldest lines should be dropped")
    }

    @Test static func historyGrowsToTheCapThenTrimsInOneUpdate() throws {
        let store = makeStore()
        let first = try open(store)
        let fill = (0..<WorkerChatStore.maxLines).map { entry(0, "w1", "say", "line \($0)") }
        _ = store.receive(WorkerFeedPayload(entries: fill), for: first)
        expect(store.lines.count == WorkerChatStore.maxLines, "history should grow to the cap without trimming, got \(store.lines.count)")
        expect(store.trimCount == 0, "history at the cap should not trim yet")

        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "over the cap")]), for: first)
        expect(store.lines.count == WorkerChatStore.trimTarget, "one line over the cap should trim straight to \(WorkerChatStore.trimTarget), got \(store.lines.count)")
        expect(store.trimCount == 1, "the trim should count once, got \(store.trimCount)")
        expect(!store.lastUpdateAppended, "a trim should not count as an append")
        expect(store.revision > 0, "every replacement of the lines should advance the revision")

        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "say", "after trim")]), for: first)
        expect(store.trimCount == 1, "arrivals after a trim should grow the history again without trimming")
        expect(store.lines.count == WorkerChatStore.trimTarget + 1, "the next arrival should append, got \(store.lines.count)")
        expect(store.lastUpdateAppended, "an arrival after a trim should be an append")
    }

    /// The feed fades only arrivals that sit below the old rows, so the store reports when an update
    /// added lines at the end and nothing else: an older line that sorts in above the newest is not one.
    @Test static func lastUpdateAppendedOnlyForLinesAddedAtTheEnd() throws {
        let store = makeStore()
        let first = try open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(10, "w1", "say", "one")]), for: first)
        expect(store.lastUpdateAppended, "the first lines should count as an append")
        _ = store.receive(WorkerFeedPayload(entries: [entry(20, "w1", "say", "two")]), for: first)
        expect(store.lastUpdateAppended, "a newer line should be an append")
        _ = store.receive(WorkerFeedPayload(entries: [entry(5, "w1", "say", "older")]), for: first)
        expect(!store.lastUpdateAppended, "a line that sorts above the newest should not be an append")
    }

    /// Entries in one minute, then 51 in the next: one line over `maxLines`, so the trim keeps the newest
    /// `trimTarget`, which start partway into the first minute.
    @Test static func trimKeepsTheNewestLines() throws {
        let store = makeStore()
        let first = try open(store)
        let lateCount = 51
        let earlyCount = WorkerChatStore.maxLines + 1 - lateCount
        let firstKept = earlyCount - (WorkerChatStore.trimTarget - lateCount)
        let early = (0..<earlyCount).map { entry(0, "w1", "say", "a \($0)") }
        let late = (0..<lateCount).map { entry(60, "w1", "say", "b \($0)") }
        _ = store.receive(WorkerFeedPayload(entries: early + late), for: first)

        expect(store.trimCount == 1, "the overflow should trim once, got \(store.trimCount)")
        expect(store.lines.count == WorkerChatStore.trimTarget, "a trim should keep exactly \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        expect(store.lines.first.map(lastText) == " a \(firstKept)", "the kept lines should start at the oldest of the newest entries, got \(store.lines.first.map(lastText) ?? "")")
        expect(store.lines.last.map(lastText) == " b \(lateCount - 1)", "the newest line should be kept")
        expect(!store.lines.contains { lastText($0) == " a \(firstKept - 1)" }, "the entry before the cut should be dropped")
    }

    /// A line keeps its id when the trim leaves it first, so the feed's row identity doesn't churn on
    /// the next rebuild.
    @Test static func firstLineIDStaysTheSameAcrossRebuilds() throws {
        let store = makeStore()
        let entries = (0...WorkerChatStore.maxLines).map { entry(0, "w\($0)", "action", "Bash") }
        try feed(store, entries, tracker: false)
        let firstID = store.lines.first?.id
        expect(firstID == "e\(WorkerChatStore.maxLines + 1 - WorkerChatStore.trimTarget)", "the trimmed feed should open with the oldest kept line, got \(String(describing: firstID))")

        var renamed = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
        renamed += (0...WorkerChatStore.maxLines).map { index in
            TrackerSession(id: "w\(index)", title: index == 0 ? "Renamed" : "", repoName: "Repo", role: "worker", parentID: "m")
        }
        _ = store.sync(selectedSessionID: "m", sessions: renamed, isVisible: true)
        expect(store.lines.first?.id == firstID, "the first line id should not change on a rebuild, got \(String(describing: store.lines.first?.id)) for \(String(describing: firstID))")
    }

    @Test static func trimDoesNotResurfaceDroppedLines() throws {
        let store = makeStore()
        let entries = (0...WorkerChatStore.maxLines).map { entry(0, "w\($0)", "action", "Bash") }
        try feed(store, entries, tracker: false)
        let trimmedCount = store.lines.count
        expect(store.trimCount == 1, "the overflow should trim once, got \(store.trimCount)")

        let workers = (0...WorkerChatStore.maxLines).map { index in
            TrackerSession(id: "w\(index)", title: index == 0 ? "Renamed" : "", repoName: "Repo", role: "worker", parentID: "m")
        }
        let sessions = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")] + workers
        _ = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        expect(store.lines.count == trimmedCount, "a rebuild with no new records should keep the trimmed history, got \(store.lines.count)")
        expect(store.trimCount == 1, "a rebuild with no new records should not trim again, got \(store.trimCount)")
    }

    /// Worker One casts at 09:00:00 and 09:00:59, and Worker Two's `maxLines` messages arrive later, timestamped
    /// between them. The Cast run folds both actions into its first line, the trim drops that line, and the
    /// 09:00:59 action must not come back when the feed is rebuilt.
    @Test static func droppedCastRunDoesNotComeBackOnRebuild() throws {
        let store = makeStore()
        let first = try open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: [entry(0, "w1", "action", "Bash"), entry(59, "w1", "action", "Edit")], hasMore: ["w1": true]),
            for: first
        ) else {
            return fail("has_more should request the next page")
        }
        _ = store.receive(WorkerFeedPayload(entries: (0..<WorkerChatStore.maxLines).map { entry(TimeInterval(1 + $0 % 58), "w2", "say", "b \($0)") }), for: followUp)
        expect(store.trimCount == 1, "the overflow should trim once, got \(store.trimCount)")
        expect(store.lines.count == WorkerChatStore.trimTarget, "the trim should keep \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")

        var renamed = group()
        renamed[1].title = "Renamed"
        _ = store.sync(selectedSessionID: "m", sessions: renamed, isVisible: true)
        expect(!store.lines.contains { $0.segments.first?.text == "Renamed:" }, "the dropped Cast run should not reappear after a rebuild")
        expect(!store.lines.contains { $0.segments.contains { $0.text.contains("[Edit]") } }, "the 09:00:59 action should not survive the trim")
        expect(store.lines.count == WorkerChatStore.trimTarget, "a rebuild should keep the trimmed history, got \(store.lines.count)")
        expect(store.trimCount == 1, "a rebuild with no new records should not trim again, got \(store.trimCount)")
    }

    /// One worker's actions in one minute fold into a single line, so the line trim never fires. The raw
    /// records must still stop at `maxRecords`, and the run counts only the newest of them.
    @Test static func foldedActionsStayBounded() throws {
        let store = makeStore()
        let first = try open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: (0..<WorkerChatStore.maxRecords).map { _ in entry(0, "w1", "action", "Bash") }, hasMore: ["w1": true]),
            for: first
        ) else {
            return fail("has_more should request the next page")
        }
        _ = store.receive(WorkerFeedPayload(entries: (0..<WorkerChatStore.maxRecords / 2).map { _ in entry(0, "w1", "action", "Bash") }), for: followUp)
        expect(store.lines.count == 1, "one worker's run in one minute should stay one line, got \(store.lines.count)")
        expect(store.lines.last?.segments.last?.text == " [Bash](x\(WorkerChatStore.maxRecords))", "the run should count only the \(WorkerChatStore.maxRecords) newest records, got \(store.lines.last?.segments.last?.text ?? "")")
        expect(store.trimCount == 0, "a folded run should not trim, got \(store.trimCount)")
    }

    /// A message, then same-minute actions up to `maxRecords` (two rows). The next action makes the cap drop
    /// the message, which leaves one row and no line trim. That still counts as a trim, so the follower doesn't
    /// glide the surviving row.
    @Test static func capEvictingAShownLineCountsAsTrim() throws {
        let store = makeStore()
        let first = try open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "old message")] + (0..<WorkerChatStore.maxRecords - 1).map { _ in entry(0, "w1", "action", "Bash") },
                hasMore: ["w1": true]
            ),
            for: first
        ) else {
            return fail("has_more should request the next page")
        }
        expect(store.lines.count == 2 && store.trimCount == 0, "a message and its Cast run should be two rows with no trim, got \(store.lines.count) rows and \(store.trimCount) trims")

        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "action", "Bash")]), for: followUp)
        expect(store.lines.count == 1, "the cap should evict the message, leaving one row, got \(store.lines.count)")
        expect(store.lines.first?.segments.last?.text == " [Bash](x\(WorkerChatStore.maxRecords))", "the surviving row should be the Cast run, got \(String(describing: store.lines.first?.segments))")
        expect(store.trimCount == 1, "evicting a line that was on screen should count as a trim, got \(store.trimCount)")
    }

    /// One action per minute for `maxLines` + 1 minutes from 09:00: the trim keeps the newest `trimTarget`.
    @Test static func historyKeepsNewestLinesAtLineCap() throws {
        let store = makeStore()
        let first = try open(store)
        let entries = (0...WorkerChatStore.maxLines).map { entry(TimeInterval($0 * 60), "w1", "action", "Bash") }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: first)

        expect(store.lines.count == WorkerChatStore.trimTarget, "rendered history should trim to \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        let oldestKept = clock(minutes: WorkerChatStore.maxLines + 1 - WorkerChatStore.trimTarget)
        let newest = clock(minutes: WorkerChatStore.maxLines)
        expect(store.lines.first?.time == oldestKept, "the oldest kept line should be \(oldestKept), got \(String(describing: store.lines.first?.time))")
        expect(store.lines.last?.time == newest, "the newest line should keep its time, got \(String(describing: store.lines.last?.time))")
        expect(store.lines.last?.segments.last?.text == " [Bash]", "the newest action should remain visible, got \(String(describing: store.lines.last?.segments))")
    }

    // MARK: - Helpers

    /// The HH:mm a line shows `minutes` after the 09:00 base.
    static func clock(minutes: Int) -> String {
        String(format: "%02d:%02d", 9 + minutes / 60, minutes % 60)
    }

    private static func makeStore() -> WorkerChatStore {
        WorkerChatStore(calendar: calendar)
    }

    /// 2026-10-07 09:00:00 Tokyo plus `seconds`.
    private static func base(_ seconds: TimeInterval) -> Date {
        DateComponents(calendar: calendar, timeZone: tokyo, year: 2026, month: 10, day: 7, hour: 9).date!.addingTimeInterval(seconds)
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: base(seconds))
    }

    private static func action(_ seconds: TimeInterval, _ worker: String, _ tool: String, _ summary: String?) -> WorkerFeedEntry {
        WorkerFeedEntry(timestamp: timestamp(seconds), workerID: worker, workerTitle: "Worker One", kind: "action", text: tool, summary: summary)
    }

    private static func entry(
        _ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String, title: String? = nil, reason: String? = nil,
        summary: String? = nil, id: String? = nil
    ) -> WorkerFeedEntry {
        WorkerFeedEntry(
            timestamp: timestamp(seconds),
            workerID: worker,
            workerTitle: title ?? (worker == "w1" ? "Worker One" : "Worker Two"),
            kind: kind,
            text: text,
            summary: summary,
            reason: reason,
            subagentID: id
        )
    }

    private static func group(snippet: String = "") -> [TrackerSession] {
        [
            TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master"),
            TrackerSession(id: "w1", title: "Worker One", repoName: "Repo", agent: "codex", role: "worker", snippet: snippet, parentID: "m"),
            TrackerSession(id: "w2", title: "Worker Two", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
        ]
    }

    private static func open(_ store: WorkerChatStore) throws -> WorkerFeedRequest {
        guard let request = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) else {
            throw TestFailure("opening the dock should have produced a request")
        }
        return request
    }

    /// Opens the dock and applies one response. `tracker: false` keeps tracker titles out so the
    /// feed's own titles are what shows.
    private static func feed(_ store: WorkerChatStore, _ entries: [WorkerFeedEntry], tracker: Bool = true) throws {
        let sessions = tracker
            ? group()
            : [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
                + Set(entries.map(\.workerID)).map { TrackerSession(id: $0, title: "", repoName: "Repo", role: "worker", parentID: "m") }
        let request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        _ = try store.receive(WorkerFeedPayload(entries: entries), for: #require(request))
    }

    private static func segments(_ store: WorkerChatStore, _ index: Int) throws -> [WorkerChatSegment] {
        let lines = store.lines
        return try index < lines.count ? lines.at(index).segments : []
    }

    /// Each line's text after the worker's name.
    private static func tails(_ store: WorkerChatStore) -> [String] {
        store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
    }

    private static func lastText(_ line: WorkerChatLine) -> String {
        line.segments.last?.text ?? ""
    }
}
