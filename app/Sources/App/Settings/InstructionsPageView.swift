import QuestmasterCore
import SwiftUI

/// Settings > Instructions: the three general slots, which every project's sessions get, each an editable text. A project's own
/// slot is on its page. The page scrolls; a row the keys move to scrolls into view.
struct InstructionsPageView: View {
    @ObservedObject var model: InstructionsPageModel
    @ObservedObject private var actions: InstructionsActionsModel

    init(model: InstructionsPageModel) {
        self.model = model
        actions = model.actions
    }

    var body: some View {
        let availability = actions.editAvailability(of: .general)
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Space.section) {
                    SettingsPageHeading(
                        title: "Instructions",
                        subtitle: "Added to every project's sessions when they start. A project's own instructions are on its page."
                    )
                    VStack(alignment: .leading, spacing: Space.group) {
                        ForEach(model.rows) { row in
                            InstructionsRowView(
                                row: row,
                                editor: actions.state(of: row.audience, scope: .general),
                                parts: model.parts(of: row.audience),
                                focusedPart: model.focusedPart(in: row.audience),
                                focusNonce: actions.focusNonces[row.audience] ?? 0,
                                isBusy: actions.isBusy,
                                onPart: { model.perform(InstructionsStop(audience: row.audience, part: $0)) },
                                onText: { actions.setText($0, audience: row.audience, scope: .general) },
                                onFieldFocus: { model.fieldFocusChanged(row.audience, editing: $0) }
                            )
                            .id(row.audience)
                        }
                        Text(InstructionsSettings.caption(scope: .general, edit: availability))
                            .font(Font(AppFonts.settingsDetail))
                            .foregroundStyle(AppPalette.textMeta.swiftUI)
                    }
                }
                .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
            }
            .onChange(of: model.focus.audience) { _, audience in
                reader.scrollTo(audience)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .instructionsRemoveConfirmation(actions)
    }
}
