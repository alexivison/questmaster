import Foundation
import QuestmasterCore

/// A compaction overlays a row: the plate's snippet, the Worker Log item's time slot and the portrait's ring read it from one rule
/// (`TrackerCompactingOverlay`), and the status underneath is never touched.
enum TrackerCompactingOverlayTests {
    static func run() {
        rowsDecodeTheCompactingObject()
        theOverlayShowsOverEveryStatusButStopped()
        theSnippetSaysCompacting()
        theTimeSlotSaysCompacting()
        theRingPulsesWhileCompactingAndFallsBackAfter()
        theWorkerTagRedrawsWhenTheOverlayComesAndGoes()
    }

    private static let since = Date(timeIntervalSince1970: 1_781_842_780)

    private static func row(state: String = "working", lifecycle: String = "active", compacting: Bool = true, narration: String = "Reading the diff.") -> TrackerSession {
        TrackerSession(
            id: "w", title: "Worker", repoName: "Repo", agent: "claude", role: "worker", state: state, lifecycle: lifecycle,
            parentID: "m", narration: narration, compacting: compacting ? TrackerCompacting(since: since, trigger: "auto") : nil
        )
    }

    private static func decode(_ compacting: String) -> TrackerSession? {
        let json = """
        {"id":"w","title":"W","status":"active","state":"idle","elapsed_ms":0,"worker_count":0,"agent":"claude","parent_id":"m"\(compacting)}
        """
        return try? JSONDecoder().decode(TrackerSession.self, from: Data(json.utf8))
    }

    private static func rowsDecodeTheCompactingObject() {
        let manual = decode(#","compacting":{"since":"2026-06-19T04:19:40Z","trigger":"manual"}"#)
        expect(manual?.compacting?.trigger == "manual" && manual?.compacting?.since == ISO8601DateFormatter().date(from: "2026-06-19T04:19:40Z"), "compacting should decode its trigger and start")
        expect(manual?.state == "idle", "a compaction leaves the state as it was")
        expect(decode("")?.compacting == nil, "a row with no compacting object is not compacting")
        expect(decode(#","compacting":{"trigger":"auto"}"#)?.compacting == nil, "a compacting object with no start is not read")
        expect(decode(#","compacting":{"since":"2026-06-19T04:19:40Z"}"#)?.compacting?.trigger == "", "a compacting object with no trigger still shows")
    }

    private static func theOverlayShowsOverEveryStatusButStopped() {
        for state in ["working", "idle", "done", "blocked", "needs-input", "error"] {
            expect(TrackerCompactingOverlay.isShown(for: row(state: state)), "a \(state) session that compacts shows the overlay")
            expect(!TrackerCompactingOverlay.isShown(for: row(state: state, compacting: false)), "a \(state) session that does not compact shows none")
        }
        expect(!TrackerCompactingOverlay.isShown(for: row(state: "working", lifecycle: "stopped")), "a stopped session shows no overlay, even with a stale compacting")
    }

    private static func theSnippetSaysCompacting() {
        expect(TrackerRowText.snippet(for: row()) == "compacting", "a compacting plate's snippet should say compacting, got \(TrackerRowText.snippet(for: row()))")
        expect(TrackerRowText.snippet(for: row(state: "idle")) == "compacting", "an idle session's snippet says it too (a manual compaction)")
        expect(TrackerRowText.snippet(for: row(compacting: false)) == "Reading the diff.", "the snippet returns to the narration when the compaction ends")
        var piHeading = row()
        piHeading.agent = "pi"
        piHeading.piProgress = "Reviewing index changes"
        expect(TrackerRowText.snippet(for: piHeading) == "compacting", "a compaction wins over a Pi heading")
        var shell = row()
        shell.agent = "shell"
        expect(TrackerRowText.snippet(for: shell).isEmpty, "a shell never compacts, and shows no snippet")
        expect(!TrackerRowText.snippet(for: row()).contains("auto"), "the plate does not name the trigger")
    }

    private static func theTimeSlotSaysCompacting() {
        expect(TrackerCompactingOverlay.timeSlot(for: row(), turnTime: "01m20s") == "compacting", "the time slot says compacting while the worker works")
        expect(TrackerCompactingOverlay.timeSlot(for: row(state: "idle"), turnTime: "") == "compacting", "the time slot says it for an idle worker, which has no turn time")
        expect(TrackerCompactingOverlay.timeSlot(for: row(compacting: false), turnTime: "01m20s") == "01m20s", "the turn's time returns when the compaction ends")
        expect(TrackerCompactingOverlay.timeSlot(for: row(state: "idle", compacting: false), turnTime: "").isEmpty, "an idle worker's slot is empty again")
    }

    private static func theRingPulsesWhileCompactingAndFallsBackAfter() {
        for status in [TrackerStatusKind.working, .done, .idle, .blocked, .needsInput, .error] {
            expect(TrackerPortraitRing.ring(status: status, compacting: true) == .pulsing, "a compacting \(status) session pulses")
        }
        expect(TrackerPortraitRing.ring(status: .working, compacting: false) == .spinning, "after the compaction a working session spins again")
        expect(TrackerPortraitRing.ring(status: .done, compacting: false) == .none && TrackerPortraitRing.ring(status: .idle) == .none, "after it, done and idle show no ring")
        expect(!TrackerPortraitRing.pulsing.isWorking, "a pulse is not the working ring: leaving it plays no exit")
        expect(TrackerCompactingOverlay.pulsePeriod > 0, "the pulse has a period")
    }

    private static func theWorkerTagRedrawsWhenTheOverlayComesAndGoes() {
        let workers = [WorkerLogWorker(id: "w", name: "Worker")]
        func tag(_ row: TrackerSession) -> WorkerTag? { WorkerTag.resolve(workers: workers, selectedID: "w", rows: [row]) }
        expect(tag(row()) != tag(row(compacting: false)), "a compaction starting changes what the tag draws")
        var later = row()
        later.compacting = TrackerCompacting(since: since.addingTimeInterval(60), trigger: "manual")
        expect(tag(row()) == tag(later), "a new start or trigger draws the same, so the tag is kept")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("TrackerCompactingOverlayTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
