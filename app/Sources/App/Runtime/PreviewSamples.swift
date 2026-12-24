#if DEBUG
import QuestmasterCore
import SwiftUI

/// Dev-only: the samples and hosts the render fixtures share.
@MainActor
enum PreviewSamples {
    // MARK: Tracker

    /// A store holding `repos`, with `current` the session open in the terminal.
    static func trackerStore(_ repos: [TrackerRepo], current: String? = "none") -> RuntimeStore {
        let store = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: current)
        store.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: repos)))
        return store
    }

    /// The production tracker over `store` on the window colour. `focus` is the region with the keys; the default is
    /// `TrackerRootView`'s own.
    static func tracker(_ store: RuntimeStore, focus: FocusRegion = .tracker, keyboardBridge: TrackerKeyboardBridge? = nil) -> some View {
        TrackerRootView(
            store: store,
            navigation: NavigationStore(state: AppNavigationState(focusedRegion: focus)),
            keyboardBridge: keyboardBridge,
            newSessionPresenter: NewSessionSheetPresenter(),
            destructiveConfirmationPresenter: DestructiveConfirmationPresenter()
        )
        .background(AppPalette.window.swiftUI)
    }
}
#endif
