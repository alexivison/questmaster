import Foundation
import QuestmasterCore
import Testing

struct WorkerChatScrollTests {
    @Test static func bottomEdgeInViewFollows() {
        expect(WorkerChatScroll.isAtBottom(offset: 600, viewportHeight: 400, contentHeight: 1000), "exact bottom should follow")
        expect(WorkerChatScroll.isAtBottom(offset: 598.5, viewportHeight: 400, contentHeight: 1000), "within tolerance should follow")
        expect(WorkerChatScroll.isAtBottom(offset: 640, viewportHeight: 400, contentHeight: 1000), "rubber-banding past the bottom should follow")
    }

    @Test static func scrollingAboveTheBottomStopsFollowing() {
        expect(!WorkerChatScroll.isAtBottom(offset: 552, viewportHeight: 400, contentHeight: 1000), "one k (48pt) up should stop following")
        expect(!WorkerChatScroll.isAtBottom(offset: 0, viewportHeight: 400, contentHeight: 1000), "the top should not follow")
    }

    @Test static func shortContentIsAlwaysAtTheBottomAndNeedsNoScroll() {
        expect(WorkerChatScroll.isAtBottom(offset: -252, viewportHeight: 400, contentHeight: 148), "short content hugs the bottom")
        expect(WorkerChatScroll.bottomOffset(viewportHeight: 400, contentHeight: 148) == nil, "short content has no bottom offset")
    }

    @Test static func bottomOffsetShowsTheLastPoint() {
        expect(WorkerChatScroll.bottomOffset(viewportHeight: 400, contentHeight: 1000) == 600, "bottom offset should be content minus viewport")
    }

    @Test static func glideDistanceIsCappedAtOneViewport() {
        expect(WorkerChatScroll.glideDistance(from: 100, to: 126, viewportHeight: 400) == 26, "a line arrival should glide its full height")
        expect(WorkerChatScroll.glideDistance(from: 80, to: 126, viewportHeight: 400) == 46, "a glide still in flight should add its distance to the new target")
        expect(WorkerChatScroll.glideDistance(from: 0, to: 13_971, viewportHeight: 560) == 560, "a long jump down should glide one viewport")
        expect(WorkerChatScroll.glideDistance(from: 13_971, to: 0, viewportHeight: 560) == -560, "a long jump up should glide one viewport up")
        expect(WorkerChatScroll.glideDistance(from: 500, to: 500, viewportHeight: 400) == 0, "no move should not glide")
    }
}
