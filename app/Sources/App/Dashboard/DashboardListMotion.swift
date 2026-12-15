import QuestmasterCore
import SwiftUI

/// The list's rows and groups move to their new places over `standard` on the Snappy easing when the page's heights change (a worker joins a
/// group, a pull request or artifact arrives, a message grows, a filter adds or removes groups), and a row, line or group that comes or goes fades
/// with the move. Not animated: the first layout (the value has no earlier one), scrolling (the scroller moves the AppKit clip, not a layout
/// value), and text (it never interpolates). Reduce Motion lands the change at once.
private struct DashboardListHeightMotion: ViewModifier {
    let signature: [DashboardHeightKey]
    /// Told when the rows start to move, so its last settle waits for them to come to rest.
    let scroller: DashboardListScroller
    /// The signature the list last settled on: the one before the change that is being laid out now.
    @State private var previous: [DashboardHeightKey]?

    func body(content: Content) -> some View {
        let animates = DashboardHeightMotion.animates(from: previous, to: signature)
        content
            .animation(animates ? Motion.snappyAnimation(.standard) : nil, value: signature)
            .onChange(of: signature, initial: true) { _, new in
                if DashboardHeightMotion.animates(from: previous, to: new) {
                    scroller.motionStarted()
                }
                previous = new
            }
    }
}

extension View {
    /// Moves what stands in this view to its new place when `signature` changes (`DashboardPage.heightSignature`).
    func dashboardHeightMotion(_ signature: [DashboardHeightKey], scroller: DashboardListScroller) -> some View {
        modifier(DashboardListHeightMotion(signature: signature, scroller: scroller))
    }
}
