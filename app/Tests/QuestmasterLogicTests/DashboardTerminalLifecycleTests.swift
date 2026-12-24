import QuestmasterCore
import Testing

/// The Battle Report terminal's attachment: one start at a time, and a reply counting only for the start that is still running.
struct DashboardTerminalLifecycleTests {
    private static func starting() -> (DashboardTerminalLifecycle, Int) {
        var lifecycle = DashboardTerminalLifecycle()
        _ = lifecycle.requestOpen()
        return (lifecycle, lifecycle.generation)
    }

    @Test static func theFirstRequestStartsAndTheNextWaits() {
        var lifecycle = DashboardTerminalLifecycle()
        expect(lifecycle.phase == .idle, "nothing runs yet")
        expect(lifecycle.requestOpen() == .start(generation: 1) && lifecycle.phase == .starting, "the first request starts")
        expect(lifecycle.requestOpen() == .wait && lifecycle.generation == 1, "a second waits for it")
    }

    @Test static func anAttachedTerminalIsReady() {
        var (lifecycle, generation) = starting()
        expect(lifecycle.attached(generation: generation) && lifecycle.phase == .attached, "the running start attaches")
        expect(lifecycle.requestOpen() == .ready, "and there is nothing left to do")
        expect(!lifecycle.failed(generation: generation) && lifecycle.phase == .attached, "a late failure of it changes nothing")
    }

    @Test static func aFailedStartCanBeAskedForAgain() {
        var (lifecycle, generation) = starting()
        expect(lifecycle.failed(generation: generation) && lifecycle.phase == .idle, "the running start fails")
        expect(lifecycle.requestOpen() == .start(generation: generation + 1), "and the next request starts anew")
    }

    @Test static func aReplyFromAnOlderStartChangesNothing() {
        var (lifecycle, first) = starting()
        _ = lifecycle.failed(generation: first)
        _ = lifecycle.requestOpen()
        let before = lifecycle
        expect(!lifecycle.attached(generation: first) && lifecycle == before, "its attach is stale")
        expect(!lifecycle.failed(generation: first) && lifecycle == before, "so is its failure")
    }

    @Test static func detachingDuringAStartMakesItsReplyStale() {
        var (lifecycle, generation) = starting()
        lifecycle.detached()
        expect(lifecycle.phase == .idle, "idle again")
        expect(!lifecycle.attached(generation: generation) && lifecycle.phase == .idle, "the dropped start does not attach")
    }
}
