import AppKit
import QuestmasterCore
import SwiftUI

/// The sessions list: every group, each a card of its rows and its right column, in a scroll view that follows the cursor. The rows sit in a plain stack, not a lazy one: the
/// page lists a few dozen sessions, so laziness saves nothing, and a `LazyVStack` estimates the heights of the rows it has not drawn and
/// places them again as it learns them. That cycle (measure, place, update item phases) ran for minutes on the main thread while the
/// list scrolled (the hang of 2026-12-08). A plain stack lays every row out once and measures nothing twice.
///
/// The group of the cursor is the selected one: its panel is lit and the cursor's row is outlined, and no row draws differently for it. When
/// the cursor moves the list scrolls only to bring the cursor's row into view, and a jump brings its whole group (`DashboardListScroller`).
struct DashboardListView: View {
    let page: DashboardPage
    let navigator: DashboardNavigator
    let areaFocused: Bool
    /// A modal is drawn over the page: it takes the keys from every area, and no group is lit.
    let modalDrawn: Bool
    /// The list's width, which each row reads for whether the group's right column stands.
    let listWidth: CGFloat
    /// The kinds of content the cards draw (`DashboardStore.cardContent`), and each card's form (`DashboardStore.cardForms`).
    var cardContent: Set<DashboardCardContent> = DashboardCardContent.all
    var cardForms = DashboardCardForms()
    /// A click on a row with its count (1, or 2 on the second click of a double click).
    let onClick: (String, Int) -> Void
    var onRowMenu: (DashboardRowMenuAction, String) -> Void = { _, _ in }
    /// A click on a pull request line of a group's column, and on an artifact line.
    var onOpenPullRequest: (URL) -> Void = { _ in }
    var onPullRequestMenu: (PullRequestMenuAction, String, URL?) -> Void = { _, _, _ in }
    var onOpenArtifact: (String) -> Void = { _ in }
    var onArtifactMenu: (ArtifactMenuAction, String) -> Void = { _, _ in }
    var onShowArtifacts: (String) -> Void = { _ in }

    @State private var ownScroller = DashboardListScroller()
    /// The shell's scroller, which the page switch moves too; nil takes the list's own.
    var injectedScroller: DashboardListScroller?
    private var scroller: DashboardListScroller { injectedScroller ?? ownScroller }

    /// The page opened (or appeared) with the cursor on a row: its whole group comes into view, and the row itself.
    private func openedWithCursor() {
        if let intent = navigator.revealIntent() {
            scroller.apply(intent)
        }
        scroller.cursorMoved(to: navigator.cursorID)
        trackCursorGroup(in: page.entries)
    }

    /// The scroller follows the cursor's group, so it can tell when that group grows.
    private func trackCursorGroup(in entries: [DashboardRowEntry]) {
        if let ends = Self.groupEnds(of: navigator.cursorID, in: entries) {
            scroller.trackGroup(first: ends.first, last: ends.last)
        }
    }

    private struct GroupEnds: Equatable {
        let first: String
        let last: String
    }

    private static func groupEnds(of cursorID: String?, in entries: [DashboardRowEntry]) -> GroupEnds? {
        guard let groupID = entries.first(where: { $0.id == cursorID })?.groupID else {
            return nil
        }
        let group = entries.filter { $0.groupID == groupID }
        return group.first.flatMap { first in group.last.map { GroupEnds(first: first.id, last: $0.id) } }
    }

    var body: some View {
        let entries = page.entries
        let shownGroupID = entries.first { $0.id == navigator.shownID }?.groupID
        let ends = Self.groupEnds(of: navigator.cursorID, in: entries)
        // One item width for every collapsed card, so their right columns stand at one x.
        ListScrollView(indicators: .never, fadesTopWhileScrolled: true) {
            // The groups are the stack's own children.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(page.groups) { group in
                    DashboardGroupView(
                        group: group,
                        cursorRow: group.rows.first { navigator.isRowCursor($0.id) }?.id,
                        shownRow: group.rows.first { navigator.isRowShown($0.id) }?.id,
                        groupLit: DashboardLook.groupIsLit(containsShown: group.id == shownGroupID, modalDrawn: modalDrawn),
                        areaFocused: areaFocused,
                        listWidth: listWidth,
                        cardContent: cardContent,
                        cardForm: cardForms.form(of: group.id),
                        topGap: group.id != page.groups.first?.id ? DashboardLayout.groupGap : 0,
                        scroller: scroller,
                        onClick: onClick,
                        onRowMenu: onRowMenu,
                        onOpenPullRequest: onOpenPullRequest,
                        onPullRequestMenu: onPullRequestMenu,
                        onOpenArtifact: onOpenArtifact,
                        onArtifactMenu: onArtifactMenu,
                        onShowArtifacts: onShowArtifacts,
                    )
                    .equatable()
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .dashboardHeightMotion(page.heightSignature(shown: cardContent, forms: cardForms), scroller: scroller)
        }
        .onAppear {
            navigator.onScrollAnchor = { [scroller] intent in scroller.apply(intent) }
            openedWithCursor()
        }
        .onChange(of: navigator.cursorID) { _, id in scroller.cursorMoved(to: id) }
        .onChange(of: ends) { _, _ in trackCursorGroup(in: page.entries) }
        .onChange(of: navigator.openCount) { _, _ in openedWithCursor() }
    }
}
