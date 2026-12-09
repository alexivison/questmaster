import Foundation
import QuestmasterCore

struct PageVisibilityTests {
    static func run() {
        switchingPagesSetsBothFlags()
        clockGateFollowsAppearanceAndPage()
        print("PageVisibilityTests: all tests passed")
    }

    private static func switchingPagesSetsBothFlags() {
        let pages = ShellPages()
        expect(pages.terminal.isShowing && !pages.dashboard.isShowing, "the terminal page shows first")
        pages.show(.dashboard)
        expect(!pages.terminal.isShowing && pages.dashboard.isShowing, "the Battle Report shows and the terminal page is hidden")
        pages.show(.dashboard)
        expect(!pages.terminal.isShowing && pages.dashboard.isShowing, "showing the page that shows changes nothing")
        pages.show(.terminal)
        expect(pages.terminal.isShowing && !pages.dashboard.isShowing, "the terminal page shows again")
        expect(PageVisibility.alwaysShowing.isShowing, "a view outside the shell sees a page that shows")
    }

    private static func clockGateFollowsAppearanceAndPage() {
        var gate = ClockSubscriptionGate()
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: true) == nil, "a view not on screen holds no clock")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == .subscribe, "on screen on a page that shows subscribes")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == nil, "nothing changed, nothing to do")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: false) == .unsubscribe, "a hidden page's view lets the clock go while still on screen")
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: false) == nil, "leaving a hidden page changes nothing")
        expect(gate.update(wantsClock: true, onScreen: true, pageShows: true) == .subscribe, "the page showing again takes the clock back")
        expect(gate.update(wantsClock: true, onScreen: false, pageShows: true) == .unsubscribe, "leaving the screen lets it go")
        expect(gate.update(wantsClock: false, onScreen: true, pageShows: true) == nil, "a view with no live time never subscribes")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
}
