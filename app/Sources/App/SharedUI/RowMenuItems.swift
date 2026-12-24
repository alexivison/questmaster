import QuestmasterCore
import SwiftUI

/// The items of a row's context menu (`RowMenu`), a divider between its sections: `.contextMenu { RowMenuItems(menu) { ... } }`.
/// They name no key equivalent, which would bind the key app-wide.
struct RowMenuItems<Action: Hashable & Sendable>: View {
    let menu: RowMenu<Action>
    let onAction: (Action) -> Void

    init(_ menu: RowMenu<Action>, onAction: @escaping (Action) -> Void) {
        self.menu = menu
        self.onAction = onAction
    }

    var body: some View {
        ForEach(Array(menu.sections.enumerated()), id: \.offset) { index, items in
            if index > 0 {
                Divider()
            }
            ForEach(items) { item in
                Button(item.title, role: item.isDestructive ? .destructive : nil) { onAction(item.action) }
            }
        }
    }
}
