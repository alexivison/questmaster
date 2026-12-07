import QuestmasterCore
import SwiftUI

/// Settings > Instructions: the three general slots, which every project's sessions get. A project's own slots are on its page.
struct InstructionsPageView: View {
    @ObservedObject var model: InstructionsPageModel
    @ObservedObject private var actions: InstructionsActionsModel

    init(model: InstructionsPageModel) {
        self.model = model
        actions = model.actions
    }

    var body: some View {
        let canEdit = actions.editAvailability(of: .general).isAvailable
        VStack(alignment: .leading, spacing: Space.section) {
            SettingsPageHeading(
                title: "Instructions",
                subtitle: "Added to every project's sessions when they start. A project's own instructions are on its page."
            )
            VStack(alignment: .leading, spacing: Space.group) {
                ForEach(model.rows) { row in
                    InstructionsRowView(
                        row: row,
                        focusedAction: model.focus.audience == row.audience ? model.focus.resolved(presence: actions.presence(of: .general)).action : nil,
                        canEdit: canEdit,
                        isBusy: actions.isBusy,
                        onAction: { model.perform(InstructionsStop(audience: row.audience, action: $0)) }
                    )
                }
                Text(InstructionsSettings.caption(scope: .general, edit: actions.editAvailability(of: .general)))
                    .font(Font(AppFonts.settingsDetail))
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .instructionsRemoveConfirmation(actions)
    }
}
