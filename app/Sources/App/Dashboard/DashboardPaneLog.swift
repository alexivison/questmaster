import QuestmasterCore
import SwiftUI

/// What the Log draws.
enum DashboardLogContent {
    /// A master's chat: the entries newest last.
    case chat(items: [DashboardChatItem], portrait: SessionPortrait?)
    /// A worker's recent lines, oldest first.
    case workerLines([WorkerChatLine])
    /// A master's latest message, while its conversation is not there.
    case message(DashboardPaneMessage)
    /// The ghost of the entries to come (`DashboardLogSkeleton`).
    case skeleton(isChat: Bool)
    /// Nothing to show: the figure alone.
    case empty

    var isChat: Bool {
        if case .chat = self {
            return true
        }
        return false
    }
}

/// The pane's Log body, one view for every phase (the skeleton, the chat, a worker's lines, the latest message, nothing), so the Log keeps
/// its place in the tree when the skeleton gives way to the entries. It is a scroll view that opens at its bottom (`DashboardLogArea`). A
/// master's chat fills in two steps (`DashboardChatFill`): the newest entries that fill the room first, the older ones on the next run-loop
/// turn, above them, with no glide (`WorkerChatBottomFollower` is told the content grew above the bottom). A pane for another session is
/// another view (`DashboardPaneView` keys the Log by session), so a step still to come for a session the cursor has left is dropped with it.
struct DashboardPaneLog: View {
    let content: DashboardLogContent
    /// The scroll the pane's keys last asked of the Log (`DashboardNavigator.logScroll`).
    var scroll: DashboardPaneScroll?
    /// Runs the second step: the next run-loop turn; a self-test holds it to look at the first.
    var scheduleSecondStep: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    @State private var showsAll = false

    var body: some View {
        let stepped = content.isChat && showsAll
        DashboardLogArea(revision: stepped ? 1 : 0, trimCount: stepped ? 1 : 0, scroll: scroll) { room in
            entries(room: room)
        }
        .onChange(of: content.isChat) { _, _ in showsAll = false }
    }

    @ViewBuilder
    private func entries(room: CGFloat) -> some View {
        switch content {
        case .chat(let items, let portrait):
            let count = showsAll ? items.count : DashboardChatFill.firstStepCount(of: items, room: Double(room))
            VStack(alignment: .leading, spacing: DashboardLayout.chatEntrySpacing) {
                ForEach(items.suffix(count)) { item in
                    DashboardChatEntryView(item: item, portrait: portrait)
                        .equatable()
                }
            }
            .onAppear {
                if count < items.count, !showsAll {
                    scheduleSecondStep { showsAll = true }
                }
            }
        case .workerLines(let lines):
            // The Worker Log's own rows: its spacing, padding and time column, every line in full, at the Battle Report's size.
            WorkerChatRows(lines: lines, style: .dashboard)
        case .message(let message):
            VStack(alignment: .leading, spacing: DashboardLayout.paneSpacing) {
                ForEach(Array(message.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font((message.isFinal ? AppFonts.dashboardLog : AppFonts.dashboardLogMessage).swiftUI)
                        .foregroundStyle((message.isFinal ? AppPalette.muted : AppPalette.dim).swiftUI)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .skeleton(let isChat):
            DashboardLogSkeleton(isChat: isChat)
        case .empty:
            EmptyView()
        }
    }
}
