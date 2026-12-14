import Foundation
import QuestmasterCore

struct WorkerChatTests {
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        return calendar
    }

    static func run() {
        namesAreCappedAtSixteenCharacters()
        statusLinesMuteTheVerbAndColourTheTag()
        idleAndUnknownEntriesAreNotShown()
        messageKeepsParagraphsAndItemTagsCarryTheirRarity()
        thinkingIsMutedSpeechWithNoVerbOrTag()
        reportShowsItsTextAndKeepsParagraphs()
        ordersAbsorbTheWorkingStatusThatFollows()
        ordersFoldPastAnotherWorkersLine()
        ordersStayApartFromAnythingButTheNextWorking()
        workingOnItsOwnKeepsItsStatusLine()
        workingArrivingLateFoldsIntoTheOrdersLine()
        foldedOrdersAreTrimmedWithTheirWorkingRecord()
        summonAndDismissLinesNameTheFamiliar()
        summonLinesCutCastRunsAndNeverFoldIntoThem()
        modeLinesNameTheSummonersWill()
        modeLinesIgnoreWhatTheyDoNotKnow()
        modeEntriesDecodeWithAndWithoutAReason()
        guardBlocksNameTheRuleAndKeepTheirOwnLine()
        guardBlocksEndFoldsLikeAStatus()
        compactionLinesMarkTheStartAndTheFinish()
        compactionLinesIgnoreWhatTheyDoNotKnowAndEndFolds()
        actionRunCollapsesWithCountsAndNoCommas()
        actionRunSplitsAtCalendarMinute()
        timestampsKeepFormatterOrderingAndStableTies()
        timestampsMatchLegacyFormatterAcrossDatesAndOffsets()
        lateNarrationSortsBeforeEarlierActionArrival()
        lateOtherWorkerEntryDoesNotSplitCastRun()
        actionRunClosesWhenAnotherWorkerAddsALine()
        actionRunClosesOnTheSameWorkersNextNonAction()
        lineTimesFollowTheClockMinute()
        cursorsRoundTripUnchanged()
        thinkingCursorsRoundTripAndEveryPullAsksForThinking()
        thinkingCursorsFollowAWorkerThroughARereadAndAMasterSwitch()
        newlyVisibleWorkerGetsAnInitialReadWithTheVisibleBudget()
        readdedWorkerKeepsHistoryDuringAnIncrementalPull()
        hasMoreRepullsImmediately()
        toolOnlyTrackerChangesDoNotPull()
        lastChatTimestampChangeTriggersPull()
        changeDuringAPullIsPickedUpByTheNextOne()
        failedPullRetriesOnNextSync()
        emptyStateWaitsForTheFirstWholeRead()
        emptyReasonSaysWhetherTheTabHidLines()
        attachChangeResetsTheFeed()
        hiddenAttachmentChangesResetWhenReopened()
        nonMasterRolesDoNotPull()
        unreadableWorkerShowsANoticeAndRetries()
        manyUnreadableWorkersShareOneBoundedNotice()
        removedWorkerHidesItsChatLines()
        removedWorkerDuringInitialPullKeepsTheRemainingResults()
        membershipChangesWhilePullingDoNotQueueRequests()
        departedReadErrorsStayHiddenUntilReadded()
        removeAndReAddDuringPullKeepsHistory()
        shellIsUnattached()
        historyIsBounded()
        historyGrowsToTheCapThenTrimsInOneUpdate()
        lastUpdateAppendedOnlyForLinesAddedAtTheEnd()
        trimDoesNotResurfaceDroppedLines()
        droppedCastRunDoesNotComeBackOnRebuild()
        foldedActionsStayBounded()
        capEvictingAShownLineCountsAsTrim()
        trimKeepsTheNewestLines()
        firstLineIDStaysTheSameAcrossRebuilds()
        historyKeepsNewestLinesAtLineCap()
        print("WorkerChatTests: all tests passed")
    }

    // MARK: - Lines

    private static func namesAreCappedAtSixteenCharacters() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "say", "hi", title: "exactly-16-chars"),
            entry(1, "w2", "say", "hi", title: "short"),
            entry(2, "w3", "say", "hi", title: "this title is much longer than sixteen"),
        ], tracker: false)
        expect(segments(store, 0).first?.text == "exactly-16-chars:", "a 16-character name should stay whole, got \(segments(store, 0))")
        expect(segments(store, 1).first?.text == "short:", "a short name should stay as is")
        expect(segments(store, 2).first?.text == "this title is mu…:", "a longer name should cut to 16 characters plus an ellipsis, got \(segments(store, 2))")
    }

    private static func statusLinesMuteTheVerbAndColourTheTag() {
        let store = makeStore()
        feed(store, [entry(0, "w1", "status", "working"), entry(1, "w1", "status", "done"), entry(2, "w1", "status", "blocked")])
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Started ", .muted),
                WorkerChatSegment("[Working]", .working),
            ],
            "status line mismatch: \(segments(store, 0))"
        )
        expect(segments(store, 1) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" Became ", .muted), WorkerChatSegment("[Done]", .done)], "done line mismatch: \(segments(store, 1))")
        expect(segments(store, 2) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" Became ", .muted), WorkerChatSegment("[Blocked]", .blocked)], "blocked line mismatch: \(segments(store, 2))")
    }

    /// Thinking is speech, not an event: the name, then the text, muted, with no verb and no bracketed tag. Blank thinking
    /// shows nothing, and paragraphs stay as written.
    private static func thinkingIsMutedSpeechWithNoVerbOrTag() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "thinking", "The test failed on the second case.\n\nI will read it first."),
            entry(1, "w1", "thinking", "  \n "),
        ])
        expect(store.lines.count == 1, "a blank thinking entry should produce no line, got \(store.lines.count)")
        expect(
            segments(store, 0) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" The test failed on the second case.\n\nI will read it first.", .thinking)],
            "thinking should be muted plain text and keep its paragraphs, got \(segments(store, 0))"
        )
        expect(store.lines[0].action == .thinking, "and file under Thinking, got \(store.lines[0].action)")
    }

    private static func idleAndUnknownEntriesAreNotShown() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "status", "idle"),
            entry(1, "w1", "status", "stopped"),
            entry(2, "w1", "mystery", "text"),
            entry(3, "w1", "say", "   "),
        ])
        expect(store.lines.isEmpty, "idle, unknown and blank entries should not produce lines, got \(store.lines)")
    }

    private static func messageKeepsParagraphsAndItemTagsCarryTheirRarity() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "message", "First paragraph.\n\nSecond paragraph."),
            entry(1, "w1", "report", "Tests pass."),
            entry(2, "w1", "instructions", "Write the migration first."),
        ])
        expect(
            segments(store, 0) == [WorkerChatSegment("Worker One:", .name), WorkerChatSegment(" First paragraph.\n\nSecond paragraph.", .normal)],
            "message should stay plain text and keep its paragraphs, got \(segments(store, 0))"
        )
        expect(
            segments(store, 1) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Used ", .muted),
                WorkerChatSegment("[Debriefing Stone]", .rarity(.rare)),
                WorkerChatSegment(":", .muted),
                WorkerChatSegment(" Tests pass.", .normal),
            ],
            "report line mismatch: \(segments(store, 1))"
        )
        expect(
            segments(store, 2) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Received ", .muted),
                WorkerChatSegment("[Scroll of Orders]", .rarity(.epic)),
            ],
            "instructions line mismatch: \(segments(store, 2))"
        )
        let drawn = store.lines.flatMap(\.segments).map(\.text).joined()
        expect(!drawn.contains("Write the migration"), "the orders text should not be drawn, got \(drawn)")
        expect(!drawn.contains("item"), "no line should say item any more, got \(drawn)")
    }

    /// A report's own text follows its tag, trimmed and laid out as a message is: paragraphs and line breaks stay in the
    /// segment, and the closing message the worker sends after it is a separate line.
    private static func reportShowsItsTextAndKeepsParagraphs() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "report", "\n  Done.\n\n- one\n- two  \n"),
            entry(1, "w1", "message", "Anything else?"),
        ])
        expect(store.lines.count == 2, "the report and the message after it should be two lines, got \(store.lines.count)")
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Used ", .muted),
                WorkerChatSegment("[Debriefing Stone]", .rarity(.rare)),
                WorkerChatSegment(":", .muted),
                WorkerChatSegment(" Done.\n\n- one\n- two", .normal),
            ],
            "a multi-line report should keep its line breaks, got \(segments(store, 0))"
        )
        expect(segments(store, 1).last == WorkerChatSegment(" Anything else?", .normal), "the closing message should stay its own line, got \(segments(store, 1))")
        expect(store.lines.map(\.action) == [.status, .message], "a report files under Status and a message under Message, got \(store.lines.map(\.action))")
    }

    /// The Working status that follows orders is the turn they started: one line, "Received [Scroll of Orders]", at the
    /// orders' time and with the orders' id.
    private static func ordersAbsorbTheWorkingStatusThatFollows() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(90, "w1", "status", "working"),
            entry(120, "w1", "say", "starting"),
        ])
        expect(store.lines.count == 2, "orders and the Working after them should be one line, then the say, got \(store.lines.count)")
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Received ", .muted),
                WorkerChatSegment("[Scroll of Orders]", .rarity(.epic)),
            ],
            "folded orders line mismatch: \(segments(store, 0))"
        )
        expect(store.lines[0].id == "e0" && store.lines[0].time == "09:00", "the folded line keeps the orders' id and time, got \(store.lines[0].id) at \(store.lines[0].time)")
        expect(store.lines[0].action == .status && store.lines[0].workerID == "w1", "and files under Status for its worker")
        expect(lastText(store.lines[1]) == " starting", "the line after the fold should be the next record, got \(lastText(store.lines[1]))")
    }

    /// Another worker's line between the orders and the Working does not break the fold, and keeps its own place.
    private static func ordersFoldPastAnotherWorkersLine() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(1, "w2", "say", "hello"),
            entry(2, "w2", "action", "Read"),
            entry(3, "w1", "status", "working"),
        ])
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(tails == [" Received [Scroll of Orders]", " hello", " Cast [Read]"], "the Working should fold into the orders across Worker Two's lines, got \(tails)")
        expect(store.lines.map(\.workerID) == ["w1", "w2", "w2"], "each line keeps its worker, got \(store.lines.map(\.workerID))")
    }

    /// Only the same worker's very next record folds, and only a Working one: a Cast, a message, a Done, a Blocked or a
    /// second orders closes the fold, and a second Working stays a status line.
    private static func ordersStayApartFromAnythingButTheNextWorking() {
        let store = makeStore()
        feed(store, [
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
                " Received [Scroll of Orders]", " Cast [Bash]", " Started [Working]",
                " Received [Scroll of Orders]", " ok", " Started [Working]",
                " Received [Scroll of Orders]", " Became [Done]", " Started [Working]",
                " Received [Scroll of Orders]", " Became [Blocked]",
                " Received [Scroll of Orders]", " Received [Scroll of Orders]", " Started [Working]",
            ],
            "only a Working straight after the orders should fold, got \(tails)"
        )
    }

    private static func workingOnItsOwnKeepsItsStatusLine() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "status", "working"),
            entry(1, "w2", "instructions", "for the other worker"),
            entry(2, "w1", "status", "working"),
        ])
        let tails = store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            tails == [" Started [Working]", " Received [Scroll of Orders]", " Started [Working]"],
            "a Working with no orders of its own worker before it should keep its line, got \(tails)"
        )
        expect(segments(store, 0).last == WorkerChatSegment("[Working]", .working), "and its working colour, got \(segments(store, 0))")
    }

    /// The store rebuilds every line from its records, so a Working that arrives in a later pull folds into the orders
    /// line already on screen: the line, its id and the revision stay as they were.
    private static func workingArrivingLateFoldsIntoTheOrdersLine() {
        let store = makeStore()
        let first = open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "instructions", "Write the migration first.")]), for: first)
        let before = store.lines
        let revision = store.revision
        expect(before.count == 1 && lastText(before[0]) == "[Scroll of Orders]", "the orders alone should show their line, got \(before)")

        _ = store.receive(WorkerFeedPayload(entries: [entry(5, "w1", "status", "working")]), for: first)
        expect(store.lines == before, "a late Working should fold into the orders line, got \(store.lines)")
        expect(store.revision == revision, "and change nothing the view would redraw")

        _ = store.receive(WorkerFeedPayload(entries: [entry(6, "w1", "say", "starting")]), for: first)
        expect(store.lines.count == 2 && store.lastUpdateAppended, "the next line should still append below, got \(store.lines.count)")
    }

    /// A folded line shows two records. A trim that drops the line takes both, so the Working must not come back on its
    /// own at the next rebuild.
    private static func foldedOrdersAreTrimmedWithTheirWorkingRecord() {
        let store = makeStore()
        let first = open(store)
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

    private static func summonAndDismissLinesNameTheFamiliar() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "summon", "Explore"),
            entry(1, "w1", "dismiss", "general-purpose"),
            entry(2, "w1", "summon", "  "),
        ])
        expect(store.lines.count == 2, "a blank familiar name should not produce a line, got \(store.lines.count)")
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Summoned ", .muted),
                WorkerChatSegment("[Explore]", .rarity(.common)),
            ],
            "summon line mismatch: \(segments(store, 0))"
        )
        expect(
            segments(store, 1) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Dismissed ", .muted),
                WorkerChatSegment("[general-purpose]", .rarity(.common)),
            ],
            "dismiss line mismatch: \(segments(store, 1))"
        )
        expect(store.lines.allSatisfy { $0.action == .summon }, "summon and dismiss lines should both file under Summon, got \(store.lines.map(\.action))")
    }

    /// A summon is a non-action entry, so it closes the worker's open run; the next tool call starts a new Cast line.
    private static func summonLinesCutCastRunsAndNeverFoldIntoThem() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "summon", "Explore"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "dismiss", "Explore"),
        ])
        let tails = store.lines.map(lastText)
        expect(tails == ["[Bash]", "[Explore]", "[Bash]", "[Explore]"], "summon lines should stand alone between two Cast lines, got \(tails)")
        expect(store.lines.map(\.action) == [.cast, .summon, .cast, .summon], "line actions mismatch: \(store.lines.map(\.action))")
    }

    /// A switch to the TUI is "Possessed by", a return to headless "Released from", both naming the Summoner's Will in the
    /// Possession tag; only an idle return says so, and only after the tag. The reason changes nothing else.
    private static func modeLinesNameTheSummonersWill() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "mode", "tui", reason: "jump"),
            entry(1, "w1", "mode", "headless", reason: "manual"),
            entry(2, "w1", "mode", "tui"),
            entry(3, "w1", "mode", "headless", reason: "idle"),
        ])
        let possessed = [
            WorkerChatSegment("Worker One:", .name),
            WorkerChatSegment(" Possessed by ", .muted),
            WorkerChatSegment("[Summoner's Will]", .possession),
        ]
        let released = [
            WorkerChatSegment("Worker One:", .name),
            WorkerChatSegment(" Released from ", .muted),
            WorkerChatSegment("[Summoner's Will]", .possession),
        ]
        expect(store.lines.count == 4, "every mode entry should produce a line, got \(store.lines.count)")
        expect(segments(store, 0) == possessed, "a jump to the TUI should read as possession, got \(segments(store, 0))")
        expect(segments(store, 1) == released, "a manual return should read as a release, got \(segments(store, 1))")
        expect(segments(store, 2) == possessed, "a switch with no reason should read as possession, got \(segments(store, 2))")
        expect(segments(store, 3) == released + [WorkerChatSegment(" (idle)", .muted)], "an idle return should end with a muted (idle), got \(segments(store, 3))")
        expect(store.lines.allSatisfy { $0.action == .possession }, "mode lines should file under their own Possession box, not Summon, got \(store.lines.map(\.action))")
    }

    /// A blocked call reads "Blocked by [Guard]: command (rule)": the tag in the Blocked colour, the rule a muted note, and no
    /// note when the entry names no rule. It files under Status and is never cut.
    private static func guardBlocksNameTheRuleAndKeepTheirOwnLine() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(1, "w1", "guard", "rm -rf ~/x"),
        ])
        expect(store.lines.count == 2, "every guard entry should produce a line, got \(store.lines.count)")
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Blocked by ", .muted),
                WorkerChatSegment("[Guard]", .blocked),
                WorkerChatSegment(":", .muted),
                WorkerChatSegment(" pkill node", .normal),
                WorkerChatSegment(" (process-kill)", .muted),
            ],
            "a blocked call should name its rule as a muted note, got \(segments(store, 0))"
        )
        expect(lastText(store.lines[1]) == " rm -rf ~/x", "a blocked call with no rule should end at its command, got \(lastText(store.lines[1]))")
        expect(store.lines.allSatisfy { $0.action == .status && $0.kind == .uncut }, "blocked calls should file under Status and never be cut, got \(store.lines.map { ($0.action, $0.kind) })")
    }

    /// A compaction is two lines, a start and a finish, in the Status box: "Started [Compacting] (auto)", then "Finished [Compacting] (41s)",
    /// "Failed [Compacting] (41s)" (the tag red) or, when a later event only showed it was over, "Ended [Compacting]", which claims no
    /// success and no time.
    private static func compactionLinesMarkTheStartAndTheFinish() {
        func tails(_ entries: [WorkerFeedEntry]) -> [String] {
            let store = makeStore()
            feed(store, entries)
            return store.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        }
        func finish(_ text: String, _ ms: Int?) -> WorkerFeedEntry {
            WorkerFeedEntry(timestamp: timestamp(41), workerID: "w1", workerTitle: "Worker One", kind: "compact", text: text, reason: "auto", durationMS: ms)
        }
        expect(
            tails([entry(0, "w1", "compact", "compacting", reason: "auto"), finish("compacted", 41_400)])
                == [" Started [Compacting] (auto)", " Finished [Compacting] (41s)"],
            "an auto compaction should read as a start naming the trigger and a finish naming its time"
        )
        expect(tails([entry(0, "w1", "compact", "compacting", reason: "manual")]) == [" Started [Compacting] (manual)"], "a manual start names its trigger")
        expect(tails([entry(0, "w1", "compact", "compacting")]) == [" Started [Compacting]"], "a start with no reason names no trigger")
        expect(tails([entry(0, "w1", "compact", "compacting", reason: "threshold")]) == [" Started [Compacting]"], "an unknown trigger is not named")
        expect(tails([finish("compacted", nil)]) == [" Finished [Compacting]"], "a finish with no time names none")
        expect(tails([finish("failed", 65_000)]) == [" Failed [Compacting] (1m05s)"], "a failed compaction names its time")
        expect(tails([finish("ended", nil)]) == [" Ended [Compacting]"], "an ended compaction claims no success and no time")
        expect(tails([finish("ended", 5_000)]) == [" Ended [Compacting]"], "an ended compaction never shows a time, even a sent one")
        expect(WorkerCompactPhase.durationText(milliseconds: 400) == "<1s" && WorkerCompactPhase.durationText(milliseconds: 59_400) == "59s"
            && WorkerCompactPhase.durationText(milliseconds: 59_600) == "1m00s" && WorkerCompactPhase.durationText(milliseconds: 3_725_000) == "1h02m",
            "durations should read <1s, 59s, 1m00s, 1h02m")

        let store = makeStore()
        feed(store, [entry(0, "w1", "compact", "compacting", reason: "auto"), finish("failed", 3_000)])
        expect(
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Started ", .muted),
                WorkerChatSegment("[Compacting]", .compacting),
                WorkerChatSegment(" (auto)", .muted),
            ],
            "a start's tag takes the compacting colour, got \(segments(store, 0))"
        )
        expect(segments(store, 1)[2] == WorkerChatSegment("[Compacting]", .blocked), "a failed compaction's tag takes the Blocked colour")
        expect(store.lines.allSatisfy { $0.action == .status && $0.kind == .uncut }, "compaction lines file under Status and are never cut")
    }

    /// An entry whose text is none of the four is dropped, and a compaction line ends a worker's open Cast run and orders fold.
    private static func compactionLinesIgnoreWhatTheyDoNotKnowAndEndFolds() {
        let unknown = makeStore()
        feed(unknown, [entry(0, "w1", "compact", "paused")])
        expect(unknown.lines.isEmpty, "a compact entry of unknown text should be dropped")

        let runs = makeStore()
        feed(runs, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "compact", "compacting", reason: "manual"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(
            runs.lines.map { $0.segments.dropFirst().map(\.text).joined() } == [" Cast [Bash]", " Started [Compacting] (manual)", " Cast [Bash]"],
            "a compaction line should end a Cast run"
        )
        let orders = makeStore()
        feed(orders, [
            entry(0, "w1", "instructions", "Go."),
            entry(1, "w1", "compact", "compacting", reason: "auto"),
            entry(2, "w1", "status", "working"),
        ])
        expect(orders.lines.count == 3, "a compaction line should close the orders fold, so the Working keeps its own line, got \(orders.lines.count)")
    }

    /// A blocked call ends a worker's open orders fold and Cast run, and cuts another worker's run on the All tab, as a
    /// status line does. Its place in time stays true, so the calls either side of it read as two runs.
    private static func guardBlocksEndFoldsLikeAStatus() {
        let orders = makeStore()
        feed(orders, [
            entry(0, "w1", "instructions", "Write the migration first."),
            entry(1, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "status", "working"),
        ])
        let orderTails = orders.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            orderTails == [" Received [Scroll of Orders]", " Blocked by [Guard]: pkill node (process-kill)", " Started [Working]"],
            "a blocked call should close the orders fold, so the Working reads as its own line, got \(orderTails)"
        )
        expect(orders.lines.first?.id == "e0", "the orders line keeps its own id, got \(orders.lines.first?.id ?? "none")")

        let runs = makeStore()
        feed(runs, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "action", "Bash"),
        ])
        let runTails = runs.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            runTails == [" Cast [Bash]", " Blocked by [Guard]: pkill node (process-kill)", " Cast [Bash]"],
            "a blocked call should end a Cast run, so the calls either side read as two runs, got \(runTails)"
        )

        let others = makeStore()
        feed(others, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "guard", "pkill node", reason: "process-kill"),
            entry(2, "w1", "action", "Bash"),
        ])
        let otherTails = others.lines.map { $0.segments.dropFirst().map(\.text).joined() }
        expect(
            otherTails == [" Cast [Bash]", " Blocked by [Guard]: pkill node (process-kill)", " Cast [Bash]"],
            "another worker's blocked call should cut Worker One's run, got \(otherTails)"
        )

        let statusOthers = makeStore()
        feed(statusOthers, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "status", "done"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(statusOthers.lines.count == others.lines.count, "another worker's status should cut a run the same way as its blocked call, got \(statusOthers.lines.count) lines")
    }

    /// Text is exactly `tui` or `headless`; any other mode text is skipped, and a reason is only read on a return. A mode
    /// entry is a non-action, so it closes the worker's open Cast run.
    private static func modeLinesIgnoreWhatTheyDoNotKnow() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "mode", "TUI"),
            entry(1, "w1", "mode", "future-mode"),
            entry(2, "w1", "mode", "  "),
            entry(3, "w1", "mode", "tui", reason: "idle"),
            entry(4, "w1", "mode", "headless", reason: "someday"),
        ])
        expect(store.lines.count == 2, "only exact tui and headless text should produce lines, got \(store.lines.count)")
        expect(segments(store, 0).count == 3, "an idle reason on a switch to the TUI should add nothing, got \(segments(store, 0))")
        expect(segments(store, 1).count == 3, "an unknown reason should add nothing, got \(segments(store, 1))")

        let run = makeStore()
        feed(run, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "mode", "tui", reason: "jump"),
            entry(2, "w1", "action", "Bash"),
        ])
        expect(run.lines.map(\.action) == [.cast, .possession, .cast], "a mode line should stand between two Cast lines, got \(run.lines.map(\.action))")
    }

    /// `reason` is optional on the wire, and a kind this app does not know still decodes (the store then skips it).
    private static func modeEntriesDecodeWithAndWithoutAReason() {
        let json = """
        {"entries":[
          {"timestamp":"2026-10-07T00:00:00Z","worker_id":"w1","worker_title":"Worker One","kind":"mode","text":"headless","reason":"idle"},
          {"timestamp":"2026-10-07T00:00:01Z","worker_id":"w1","kind":"mode","text":"tui"},
          {"timestamp":"2026-10-07T00:00:02Z","worker_id":"w1","kind":"from-the-future","text":"x","reason":"y","extra":{"a":1}}
        ],"cursors":{},"has_more":{}}
        """
        guard let payload = try? JSONDecoder().decode(WorkerFeedPayload.self, from: Data(json.utf8)) else {
            fail("a feed with mode entries and an unknown kind should decode")
        }
        expect(payload.entries.map(\.kind) == ["mode", "mode", "from-the-future"], "kinds mismatch: \(payload.entries.map(\.kind))")
        expect(payload.entries.map(\.reason) == ["idle", nil, "y"], "reasons mismatch: \(payload.entries.map(\.reason))")

        let store = makeStore()
        feed(store, payload.entries)
        expect(store.lines.count == 2, "the store should show the two mode entries and skip the unknown kind, got \(store.lines.count)")
        expect(segments(store, 0).last == WorkerChatSegment(" (idle)", .muted), "the decoded idle reason should reach the line, got \(segments(store, 0))")
    }

    private static func actionRunCollapsesWithCountsAndNoCommas() {
        let store = makeStore()
        feed(store, [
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
            segments(store, 0) == [
                WorkerChatSegment("Worker One:", .name),
                WorkerChatSegment(" Cast ", .muted),
                WorkerChatSegment("[Bash](x3) [Edit](x4)", .rarity(.common)),
            ],
            "collapsed run mismatch: \(segments(store, 0))"
        )

        let single = makeStore()
        feed(single, [entry(0, "w1", "action", "Bash")])
        expect(segments(single, 0).last?.text == "[Bash]", "a single call should show no count, got \(segments(single, 0))")
    }

    private static func actionRunSplitsAtCalendarMinute() {
        let store = makeStore()
        feed(store, [
            entry(5, "w1", "action", "Bash"),
            entry(20, "w1", "action", "Edit"),
            entry(60, "w1", "action", "Bash"),
        ])

        let entries = store.lines
        expect(entries.map(\.time) == ["09:00", "09:01"], "a run should be stamped with its first action's minute, got \(entries.map(\.time))")
        expect(entries.count == 2, "same-minute actions should fold and the next minute should split, got \(entries.count)")
        expect(entries[0].segments.dropFirst().map(\.text) == [" Cast ", "[Bash] [Edit]"], "same-minute actions should fold, got \(entries[0].segments)")
        expect(entries[1].segments.dropFirst().map(\.text) == [" Cast ", "[Bash]"], "the next-minute action should start a fresh run, got \(entries[1].segments)")
    }

    private static func timestampsKeepFormatterOrderingAndStableTies() {
        let store = makeStore()
        let first = open(store)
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
            fail("has_more should request the next page")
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

    private static func timestampsMatchLegacyFormatterAcrossDatesAndOffsets() {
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
        let expected = inputs.enumerated().map { index, timestamp -> (Date, Int, String) in
            guard let date = fractional.date(from: timestamp) ?? plain.date(from: timestamp) else {
                fail("legacy formatter rejected fixture \(timestamp)")
            }
            return (date, index, timestamp)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { " " + $0.2 }

        let store = makeStore()
        feed(store, inputs.map { WorkerFeedEntry(timestamp: $0, workerID: "w1", kind: "say", text: $0) })
        expect(store.lines.map(lastText) == expected, "timestamp ordering and ties should match the legacy formatter across dates and offsets")
    }

    private static func lateNarrationSortsBeforeEarlierActionArrival() {
        let store = makeStore()
        let first = open(store)
        let followUp = store.receive(
            WorkerFeedPayload(entries: [
                entry(1, "w1", "action", "Read"),
                entry(3, "w1", "action", "Edit"),
            ], hasMore: ["w1": true]),
            for: first
        )
        expect(followUp != nil, "has_more should request the next page")
        expect(store.lines.count == 1, "adjacent actions should initially collapse into one Cast run")
        _ = store.receive(
            WorkerFeedPayload(entries: [entry(2, "w1", "say", "Reading the README.")]),
            for: followUp!
        )

        let entries = store.lines
        expect(entries.count == 3, "expected action, say and action rows, got \(entries.count)")
        expect(entries[0].segments.dropFirst().map(\.text) == [" Cast ", "[Read]"], "first action should precede the late say")
        expect(entries[1].segments.last?.text == " Reading the README.", "late say should sort between the already displayed actions")
        expect(entries[2].segments.dropFirst().map(\.text) == [" Cast ", "[Edit]"], "late say should split the Cast run")
    }

    private static func lateOtherWorkerEntryDoesNotSplitCastRun() {
        let store = makeStore()
        let first = open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: [
                entry(1, "w1", "action", "Read"),
                entry(3, "w1", "action", "Edit"),
            ], hasMore: ["w1": true]),
            for: first
        ) else {
            fail("has_more should request the next page")
        }
        expect(store.lines.count == 1, "the first pull should combine adjacent actions")
        let originalID = store.lines.first?.id

        _ = store.receive(WorkerFeedPayload(entries: [entry(2, "w2", "action", "Read")]), for: followUp)

        let entries = store.lines
        expect(entries.count == 2, "a late other-worker entry should follow the existing Cast line, got \(entries.count)")
        expect(entries.first?.id == originalID, "the Cast line should keep its id after a late entry")
        expect(entries.first?.segments.dropFirst().map(\.text) == [" Cast ", "[Read] [Edit]"], "the Cast line should remain folded, got \(entries.first?.segments ?? [])")
        expect(entries.last?.segments.first?.text == "Worker Two:", "the late entry should follow the Cast line")
    }

    private static func actionRunClosesWhenAnotherWorkerAddsALine() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w2", "action", "Read"),
            entry(2, "w1", "action", "Edit"),
        ])
        let lines = store.lines
        expect(lines.count == 3, "interleaved workers should produce three Cast lines, got \(lines.count)")
        expect(lines.map { $0.segments.first?.text } == ["Worker One:", "Worker Two:", "Worker One:"], "Cast lines should keep arrival order, got \(lines)")
        expect(lines.map { $0.segments.last?.text } == ["[Bash]", "[Read]", "[Edit]"], "each interleaved action should keep its own Cast line, got \(lines)")
    }

    private static func actionRunClosesOnTheSameWorkersNextNonAction() {
        let store = makeStore()
        feed(store, [
            entry(0, "w1", "action", "Bash"),
            entry(1, "w1", "say", "done with that"),
            entry(2, "w1", "action", "Bash"),
            entry(3, "w1", "action", "Bash"),
        ])
        let lines = store.lines
        expect(lines.count == 3, "a say should close the run and the next action open a new one, got \(lines.count)")
        expect(lines[0].segments.last?.text == "[Bash]", "the closed run keeps its own count")
        expect(lines[2].segments.last?.text == "[Bash](x2)", "the new run counts only its own calls, got \(lines[2].segments)")
    }

    // MARK: - Times

    private static func lineTimesFollowTheClockMinute() {
        let store = makeStore()
        feed(store, [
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
        feed(utcStore, [entry(0, "w1", "say", "a"), entry(59, "w1", "say", "b"), entry(60, "w1", "say", "c")])
        expect(utcStore.lines.map(\.time) == ["00:00", "00:00", "00:01"], "UTC line times were \(utcStore.lines.map(\.time))")
    }

    // MARK: - Pulling

    private static func cursorsRoundTripUnchanged() {
        let store = makeStore()
        let first = open(store)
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
    private static func thinkingCursorsRoundTripAndEveryPullAsksForThinking() {
        let store = makeStore()
        let first = open(store)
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
            fail("a changed worker should produce the next pull")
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
    private static func thinkingCursorsFollowAWorkerThroughARereadAndAMasterSwitch() {
        let store = makeStore()
        let first = open(store)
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
        let complete = store.receive(
            WorkerFeedPayload(
                entries: [entry(2, "w3", "thinking", "visible thinking")],
                cursors: ["w1": w1State, "w3": WorkerFeedCursor(offset: 5, fileID: "w3-file")],
                thinkingCursors: ["w1": w1Thinking, "w3": w3Thinking]
            ),
            for: retry!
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

    private static func newlyVisibleWorkerGetsAnInitialReadWithTheVisibleBudget() {
        let store = makeStore()
        let first = open(store)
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

        let complete = store.receive(
            WorkerFeedPayload(
                entries: [entry(2, "w3", "say", "visible report")],
                cursors: ["w1": w1Cursor, "w2": w2Cursor, "w3": staleHiddenCursor]
            ),
            for: retry!
        )
        expect(complete == nil, "a complete reread should not queue another request")
        expect(store.lines.contains { $0.segments.last?.text == " kept" }, "the existing visible workers' history should be retained")
        expect(store.lines.contains { $0.segments.last?.text == " visible report" }, "the new visible worker's initial history should be shown after rereading")
    }

    private static func readdedWorkerKeepsHistoryDuringAnIncrementalPull() {
        let store = makeStore()
        let initial = open(store)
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
        let followUp = store.receive(
            WorkerFeedPayload(entries: [entry(2, "w2", "report", "incremental report")], cursors: ["w2": after]),
            for: incremental!
        )
        let reports = store.lines.filter { $0.workerID == "w2" && $0.action == .status }
        expect(reports.count == 2, "the readded worker should keep its retained report and apply the incremental report")
        expect(followUp?.cursors["w2"] == after, "the follow-up should carry the advanced cursor without a tail reread")
    }

    private static func hasMoreRepullsImmediately() {
        let store = makeStore()
        let first = open(store)
        let second = store.receive(
            WorkerFeedPayload(cursors: ["w1": WorkerFeedCursor(offset: 10, fileID: "a")], hasMore: ["w1": true, "w2": false]),
            for: first
        )
        expect(second != nil, "has_more should pull again straight away")
        expect(second?.cursors["w1"]?.offset == 10, "the re-pull should carry the new cursor")
        let third = store.receive(WorkerFeedPayload(cursors: ["w1": WorkerFeedCursor(offset: 20, fileID: "a")], hasMore: ["w1": false]), for: second!)
        expect(third == nil, "no has_more means no further pull")
    }

    private static func toolOnlyTrackerChangesDoNotPull() {
        let store = makeStore()
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: false) == nil, "a closed dock should not pull")
        let first = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true)
        expect(first != nil, "opening the dock should pull")
        _ = store.receive(WorkerFeedPayload(), for: first!)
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

    private static func lastChatTimestampChangeTriggersPull() {
        let store = makeStore()
        let first = open(store)
        _ = store.receive(WorkerFeedPayload(), for: first)
        var updated = group()
        updated[1].lastChatAt = base(1)
        expect(store.sync(selectedSessionID: "m", sessions: updated, isVisible: true) != nil, "new worker chat should trigger a pull")
    }

    private static func changeDuringAPullIsPickedUpByTheNextOne() {
        let store = makeStore()
        let first = open(store)
        var changed = group(snippet: "changed")
        changed[1].lastChatAt = base(1)
        expect(store.sync(selectedSessionID: "m", sessions: changed, isVisible: true) == nil, "only one pull should be in flight")
        let followUp = store.receive(WorkerFeedPayload(), for: first)
        expect(followUp != nil, "the change seen mid-pull should trigger a follow-up")
    }

    private static func failedPullRetriesOnNextSync() {
        let store = makeStore()
        let first = open(store)
        store.fail(first)
        let retry = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true)
        expect(retry != nil, "a failed pull should retry on the next sync")
    }

    /// An empty reply has nothing yet; a worker tab that hides every line the feed has is a no-match.
    private static func emptyReasonSaysWhetherTheTabHidLines() {
        let whole = makeStore()
        _ = whole.receive(WorkerFeedPayload(), for: open(whole))
        expect(whole.emptyReason == .nothingYet, "an empty whole reply has nothing yet")

        let tabbed = makeStore()
        feed(tabbed, [entry(0, "w1", "say", "hello")])
        tabbed.selectWorker("w2")
        expect(tabbed.isKnownEmpty && tabbed.emptyReason == .noMatch, "a tab that hides every line is a no-match")
        tabbed.selectWorker(nil)
        expect(!tabbed.isKnownEmpty, "back on All the line shows again")
    }

    /// The dock's empty icon means "read, and nothing there": never while the first read is pending, failed or partial, and
    /// not again after a switch until the new master's own first read comes back.
    private static func emptyStateWaitsForTheFirstWholeRead() {
        let store = makeStore()
        expect(!store.isKnownEmpty, "a store with no master has read nothing")
        let first = open(store)
        expect(store.isAttached && !store.isKnownEmpty, "attached with the first read pending is blank, not empty")
        _ = store.receive(WorkerFeedPayload(), for: first)
        expect(store.isKnownEmpty, "an empty whole reply should show the empty state")
        let live = makeStore()
        feed(live, [entry(0, "w1", "say", "hello")])
        expect(!live.isKnownEmpty && live.lines.count == 1, "a feed with lines is not empty")

        let otherMaster = [
            TrackerSession(id: "m2", title: "Other", repoName: "Repo", role: "master"),
            TrackerSession(id: "x1", title: "X", repoName: "Repo", agent: "codex", role: "worker", parentID: "m2"),
        ]
        let second = store.sync(selectedSessionID: "m2", sessions: otherMaster, isVisible: true)!
        expect(!store.isKnownEmpty, "switching master clears the feed and must not flash the empty state before its reply")
        _ = store.receive(WorkerFeedPayload(), for: first)
        expect(!store.isKnownEmpty, "a late reply for the old master changes nothing")
        _ = store.receive(WorkerFeedPayload(), for: second)
        expect(store.isKnownEmpty, "the new master's empty reply shows the empty state")

        let failing = makeStore()
        let attempt = open(failing)
        failing.fail(attempt)
        expect(!failing.isKnownEmpty, "a failed first read leaves the chat blank")
        let retry = failing.sync(selectedSessionID: "m", sessions: group(), isVisible: true)!
        expect(!failing.isKnownEmpty, "and so does its retry while pending")
        _ = failing.receive(WorkerFeedPayload(), for: retry)
        expect(failing.isKnownEmpty, "the retry's empty reply shows the empty state")

        let partial = makeStore()
        let unreadable = partial.receive(WorkerFeedPayload(errors: ["w2": "permission denied"]), for: open(partial))
        expect(unreadable == nil && !partial.isKnownEmpty, "a reply with an unreadable log may be hiding lines: blank")
        expect(partial.readNotice == "Couldn't read Worker Two's activity", "the notice says what failed, got \(String(describing: partial.readNotice))")
        let more = makeStore()
        let followUp = more.receive(WorkerFeedPayload(hasMore: ["w1": true]), for: open(more))
        expect(followUp != nil && !more.isKnownEmpty, "a reply with more to read is not the whole read")
        _ = more.receive(WorkerFeedPayload(), for: followUp!)
        expect(more.isKnownEmpty, "the last page, empty, shows the empty state")
    }

    // MARK: - Attach

    private static func attachChangeResetsTheFeed() {
        let store = makeStore()
        let first = open(store)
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

    private static func hiddenAttachmentChangesResetWhenReopened() {
        let store = makeStore()
        let first = open(store)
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

    private static func nonMasterRolesDoNotPull() {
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

    private static func unreadableWorkerShowsANoticeAndRetries() {
        let store = makeStore()
        let request = open(store)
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
        _ = store.receive(WorkerFeedPayload(), for: retry!)
        expect(store.readNotice == nil, "a clean pull should clear the notice")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "no error and no change should not pull")
    }

    private static func manyUnreadableWorkersShareOneBoundedNotice() {
        func sameTitled(_ ids: [String]) -> [TrackerSession] {
            [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
                + ids.map { TrackerSession(id: $0, title: "Same", repoName: "Repo", agent: "codex", role: "worker", parentID: "m") }
        }
        let store = makeStore()
        let request = store.sync(selectedSessionID: "m", sessions: sameTitled(["a", "b"]), isVisible: true)!
        _ = store.receive(WorkerFeedPayload(errors: ["a": "denied", "b": "denied"]), for: request)
        expect(store.readNotice == "Couldn't read activity for Same, Same", "two same-titled workers should both be named, got \(String(describing: store.readNotice))")

        let more = store.sync(selectedSessionID: "m", sessions: sameTitled(["a", "b", "c", "d", "e"]), isVisible: true)!
        _ = store.receive(WorkerFeedPayload(errors: ["a": "x", "b": "x", "c": "x", "d": "x", "e": "x"]), for: more)
        expect(store.readNotice == "Couldn't read activity for Same, Same (+3)", "extra workers should be counted, got \(String(describing: store.readNotice))")
    }

    private static func removedWorkerHidesItsChatLines() {
        let store = makeStore()
        let first = open(store)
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
    private static func removedWorkerDuringInitialPullKeepsTheRemainingResults() {
        let store = makeStore()
        let first = open(store)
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

    private static func membershipChangesWhilePullingDoNotQueueRequests() {
        let store = makeStore()
        let first = open(store)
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

    private static func departedReadErrorsStayHiddenUntilReadded() {
        let store = makeStore()
        let first = open(store)
        _ = store.receive(WorkerFeedPayload(errors: ["w1": "permission denied"]), for: first)
        expect(store.readNotice == "Couldn't read Worker One's activity", "current worker errors should be shown")

        let remainingGroup = group().filter { $0.id != "w1" }
        let next = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        expect(next != nil && store.readNotice == nil, "a departed worker's error should be hidden")
        expect(store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) == nil, "re-adding should keep the in-flight request")
        expect(store.readNotice == "Couldn't read Worker One's activity", "the cached error should return when the worker rejoins")
    }

    private static func removeAndReAddDuringPullKeepsHistory() {
        let store = makeStore()
        let first = open(store)
        // B's run fits what a hidden worker keeps (`trimTarget`), so all of it should come back.
        let hiddenRun = WorkerChatStore.trimTarget
        let initialEntries = (0..<100).map { _ in entry(0, "w1", "action", "Bash") }
            + (0..<hiddenRun).map { _ in entry(0, "w2", "action", "Read") }
        _ = store.receive(WorkerFeedPayload(entries: initialEntries), for: first)

        let remainingGroup = group().filter { $0.id != "w2" }
        let pull = store.sync(selectedSessionID: "m", sessions: remainingGroup, isVisible: true)
        expect(pull != nil, "removing a worker should request the current group")
        let additions = (0..<100).map { _ in entry(1, "w1", "action", "Bash") }
        let pending = store.receive(WorkerFeedPayload(entries: additions, hasMore: ["w1": true]), for: pull!)
        let aLines = store.lines.filter { $0.agent == "codex" }
        expect(aLines.count == 1 && aLines[0].segments.last?.text == "[Bash](x200)", "visible worker history should keep all 200 actions")
        expect(pending != nil, "has_more should leave one pull in flight")

        var rejoinedGroup = group()
        rejoinedGroup[2].title = ""
        expect(store.sync(selectedSessionID: "m", sessions: rejoinedGroup, isVisible: true) == nil, "re-adding should keep the existing pull")
        let bLines = store.lines.filter { $0.agent == "claude" }
        expect(bLines.count == 1 && bLines[0].segments.last?.text == "[Read](x\(hiddenRun))", "re-adding B should restore its retained hidden history")
        expect(bLines[0].segments.first?.text == "Worker Two:", "the cached feed name should survive the omission")
    }

    private static func shellIsUnattached() {
        let store = makeStore()
        let shell = [TrackerSession(id: "s", title: "Shell", repoName: "Repo", agent: "shell", role: "shell")]
        expect(store.sync(selectedSessionID: "s", sessions: shell, isVisible: true) == nil, "shell has nothing to pull")
        expect(!store.isAttached && store.lines.isEmpty, "shell should be unattached and empty")
        expect(store.sync(selectedSessionID: nil, sessions: shell, isVisible: true) == nil, "no selection has nothing to pull")
        expect(!store.isAttached, "no selection is unattached")
    }

    // MARK: - History

    private static func historyIsBounded() {
        let store = makeStore()
        let first = open(store)
        let entries = (0..<(WorkerChatStore.maxLines + 100)).map { entry(TimeInterval($0), "w1", "say", "line \($0)") }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: first)
        expect(store.lines.count == WorkerChatStore.trimTarget, "an overflowing history should trim to \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        expect(store.trimCount == 1, "one overflowing payload should trim once, got \(store.trimCount)")
        expect(store.lines.first.map(lastText) == " line \(WorkerChatStore.maxLines + 100 - WorkerChatStore.trimTarget)", "the kept lines should start at the oldest of the newest \(WorkerChatStore.trimTarget), got \(store.lines.first.map(lastText) ?? "")")
        expect(store.lines.last.map(lastText) == " line \(WorkerChatStore.maxLines + 99)", "the newest line should be kept")
        expect(!store.lines.contains { lastText($0) == " line 0" }, "the oldest lines should be dropped")
    }

    private static func historyGrowsToTheCapThenTrimsInOneUpdate() {
        let store = makeStore()
        let first = open(store)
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
    private static func lastUpdateAppendedOnlyForLinesAddedAtTheEnd() {
        let store = makeStore()
        let first = open(store)
        _ = store.receive(WorkerFeedPayload(entries: [entry(10, "w1", "say", "one")]), for: first)
        expect(store.lastUpdateAppended, "the first lines should count as an append")
        _ = store.receive(WorkerFeedPayload(entries: [entry(20, "w1", "say", "two")]), for: first)
        expect(store.lastUpdateAppended, "a newer line should be an append")
        _ = store.receive(WorkerFeedPayload(entries: [entry(5, "w1", "say", "older")]), for: first)
        expect(!store.lastUpdateAppended, "a line that sorts above the newest should not be an append")
    }

    /// Entries in one minute, then 51 in the next: one line over `maxLines`, so the trim keeps the newest
    /// `trimTarget`, which start partway into the first minute.
    private static func trimKeepsTheNewestLines() {
        let store = makeStore()
        let first = open(store)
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
    private static func firstLineIDStaysTheSameAcrossRebuilds() {
        let store = makeStore()
        let entries = (0...WorkerChatStore.maxLines).map { entry(0, "w\($0)", "action", "Bash") }
        feed(store, entries, tracker: false)
        let firstID = store.lines.first?.id
        expect(firstID == "e\(WorkerChatStore.maxLines + 1 - WorkerChatStore.trimTarget)", "the trimmed feed should open with the oldest kept line, got \(String(describing: firstID))")

        var renamed = [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
        renamed += (0...WorkerChatStore.maxLines).map { index in
            TrackerSession(id: "w\(index)", title: index == 0 ? "Renamed" : "", repoName: "Repo", role: "worker", parentID: "m")
        }
        _ = store.sync(selectedSessionID: "m", sessions: renamed, isVisible: true)
        expect(store.lines.first?.id == firstID, "the first line id should not change on a rebuild, got \(String(describing: store.lines.first?.id)) for \(String(describing: firstID))")
    }

    private static func trimDoesNotResurfaceDroppedLines() {
        let store = makeStore()
        let entries = (0...WorkerChatStore.maxLines).map { entry(0, "w\($0)", "action", "Bash") }
        feed(store, entries, tracker: false)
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
    private static func droppedCastRunDoesNotComeBackOnRebuild() {
        let store = makeStore()
        let first = open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: [entry(0, "w1", "action", "Bash"), entry(59, "w1", "action", "Edit")], hasMore: ["w1": true]),
            for: first
        ) else {
            fail("has_more should request the next page")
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
    private static func foldedActionsStayBounded() {
        let store = makeStore()
        let first = open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(entries: (0..<WorkerChatStore.maxRecords).map { _ in entry(0, "w1", "action", "Bash") }, hasMore: ["w1": true]),
            for: first
        ) else {
            fail("has_more should request the next page")
        }
        _ = store.receive(WorkerFeedPayload(entries: (0..<WorkerChatStore.maxRecords / 2).map { _ in entry(0, "w1", "action", "Bash") }), for: followUp)
        expect(store.lines.count == 1, "one worker's run in one minute should stay one line, got \(store.lines.count)")
        expect(store.lines.last?.segments.last?.text == "[Bash](x\(WorkerChatStore.maxRecords))", "the run should count only the \(WorkerChatStore.maxRecords) newest records, got \(store.lines.last?.segments.last?.text ?? "")")
        expect(store.trimCount == 0, "a folded run should not trim, got \(store.trimCount)")
    }

    /// A message, then same-minute actions up to `maxRecords` (two rows). The next action makes the cap drop
    /// the message, which leaves one row and no line trim. That still counts as a trim, so the follower doesn't
    /// glide the surviving row.
    private static func capEvictingAShownLineCountsAsTrim() {
        let store = makeStore()
        let first = open(store)
        guard let followUp = store.receive(
            WorkerFeedPayload(
                entries: [entry(0, "w1", "say", "old message")] + (0..<WorkerChatStore.maxRecords - 1).map { _ in entry(0, "w1", "action", "Bash") },
                hasMore: ["w1": true]
            ),
            for: first
        ) else {
            fail("has_more should request the next page")
        }
        expect(store.lines.count == 2 && store.trimCount == 0, "a message and its Cast run should be two rows with no trim, got \(store.lines.count) rows and \(store.trimCount) trims")

        _ = store.receive(WorkerFeedPayload(entries: [entry(0, "w1", "action", "Bash")]), for: followUp)
        expect(store.lines.count == 1, "the cap should evict the message, leaving one row, got \(store.lines.count)")
        expect(store.lines.first?.segments.last?.text == "[Bash](x\(WorkerChatStore.maxRecords))", "the surviving row should be the Cast run, got \(String(describing: store.lines.first?.segments))")
        expect(store.trimCount == 1, "evicting a line that was on screen should count as a trim, got \(store.trimCount)")
    }

    /// One action per minute for `maxLines` + 1 minutes from 09:00: the trim keeps the newest `trimTarget`.
    private static func historyKeepsNewestLinesAtLineCap() {
        let store = makeStore()
        let first = open(store)
        let entries = (0...WorkerChatStore.maxLines).map { entry(TimeInterval($0 * 60), "w1", "action", "Bash") }
        _ = store.receive(WorkerFeedPayload(entries: entries), for: first)

        expect(store.lines.count == WorkerChatStore.trimTarget, "rendered history should trim to \(WorkerChatStore.trimTarget) lines, got \(store.lines.count)")
        let oldestKept = clock(minutes: WorkerChatStore.maxLines + 1 - WorkerChatStore.trimTarget)
        let newest = clock(minutes: WorkerChatStore.maxLines)
        expect(store.lines.first?.time == oldestKept, "the oldest kept line should be \(oldestKept), got \(String(describing: store.lines.first?.time))")
        expect(store.lines.last?.time == newest, "the newest line should keep its time, got \(String(describing: store.lines.last?.time))")
        expect(store.lines.last?.segments.last?.text == "[Bash]", "the newest action should remain visible, got \(String(describing: store.lines.last?.segments))")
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

    private static func entry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String, title: String? = nil, reason: String? = nil) -> WorkerFeedEntry {
        WorkerFeedEntry(
            timestamp: timestamp(seconds),
            workerID: worker,
            workerTitle: title ?? (worker == "w1" ? "Worker One" : "Worker Two"),
            kind: kind,
            text: text,
            reason: reason
        )
    }

    private static func group(snippet: String = "") -> [TrackerSession] {
        [
            TrackerSession(id: "m", title: "Master", repoName: "Repo", agent: "claude", role: "master"),
            TrackerSession(id: "w1", title: "Worker One", repoName: "Repo", agent: "codex", role: "worker", snippet: snippet, parentID: "m"),
            TrackerSession(id: "w2", title: "Worker Two", repoName: "Repo", agent: "claude", role: "worker", parentID: "m"),
        ]
    }

    private static func open(_ store: WorkerChatStore) -> WorkerFeedRequest {
        guard let request = store.sync(selectedSessionID: "m", sessions: group(), isVisible: true) else {
            fail("opening the dock should have produced a request")
        }
        return request
    }

    /// Opens the dock and applies one response. `tracker: false` keeps tracker titles out so the
    /// feed's own titles are what shows.
    private static func feed(_ store: WorkerChatStore, _ entries: [WorkerFeedEntry], tracker: Bool = true) {
        let sessions = tracker
            ? group()
            : [TrackerSession(id: "m", title: "Master", repoName: "Repo", role: "master")]
                + Set(entries.map(\.workerID)).map { TrackerSession(id: $0, title: "", repoName: "Repo", role: "worker", parentID: "m") }
        let request = store.sync(selectedSessionID: "m", sessions: sessions, isVisible: true)
        _ = store.receive(WorkerFeedPayload(entries: entries), for: request!)
    }

    private static func segments(_ store: WorkerChatStore, _ index: Int) -> [WorkerChatSegment] {
        let lines = store.lines
        return index < lines.count ? lines[index].segments : []
    }

    private static func lastText(_ line: WorkerChatLine) -> String {
        line.segments.last?.text ?? ""
    }

    private static func fail(_ message: String) -> Never {
        fputs("WorkerChatTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }
}
