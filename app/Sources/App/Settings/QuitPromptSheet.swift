import AppKit
import QuestmasterCore
import SwiftUI

/// The sheet Quit raises while instructions have unsaved text: what it lists, which button the keys are on, and what each button
/// does. The decisions (the order, the labels, the sentence, where Save all ends) are `InstructionsDrafts`'s; the presenter that
/// made this model runs the buttons.
@MainActor
final class QuitPromptModel: ObservableObject, Identifiable {
    let slots: [DirtyInstructionsSlot]
    @Published private(set) var focus = QuitPromptButton.initial
    /// Save all is waiting on its writes: every key but Esc's is held, and Esc waits too.
    @Published var saving = false

    private var decide: (QuitPromptButton) -> Void

    init(slots: [DirtyInstructionsSlot], decide: @escaping (QuitPromptButton) -> Void = { _ in }) {
        self.slots = slots
        self.decide = decide
    }

    /// The presenter sets what the buttons do once it holds the model.
    func setDecision(_ decide: @escaping (QuitPromptButton) -> Void) {
        self.decide = decide
    }

    var message: String { InstructionsDrafts.quitMessage(count: slots.count) }

    /// j and l forward, k and h back, round the three buttons.
    func moveFocus(by delta: Int) {
        focus = focus.moved(by: delta)
    }

    func press(_ button: QuitPromptButton) {
        guard !saving else {
            return
        }
        focus = button
        decide(button)
    }

    func handle(_ event: NSEvent) -> Bool {
        ModalKeyActions(
            context: { [self] in ModalKeyContext(focus: .select, fieldCount: QuitPromptButton.allCases.count, hasTextFields: false, submitting: saving, submits: true) },
            submit: { [self] in press(focus) },
            cancel: { [self] in press(.cancel) },
            moveFocus: { [self] in moveFocus(by: $0) },
            cycle: { [self] in moveFocus(by: $0) }
        ).handle(event)
    }
}

enum QuitPromptMetrics {
    static let width: CGFloat = 480
    static let buttonWidth: CGFloat = 120
    static let maxListHeight = ControlHeight.row * 6
}

/// "Unsaved instructions": the count, the slots that would be lost, and Cancel, Discard and Save all.
struct QuitPromptSheetView: View {
    @ObservedObject var model: QuitPromptModel

    var body: some View {
        VStack(spacing: 0) {
            ModalSheetHeader(title: InstructionsDrafts.quitTitle)
            VStack(alignment: .leading, spacing: Space.item) {
                Text(model.message)
                    .font(AppFonts.body.swiftUI)
                    .foregroundStyle(AppPalette.muted.swiftUI)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.row) {
                        ForEach(model.slots, id: \.slot) { dirty in
                            Text(dirty.label)
                                .font(AppFonts.body.swiftUI)
                                .foregroundStyle(AppPalette.textBody.swiftUI)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: QuitPromptMetrics.maxListHeight)
            }
            .padding(.horizontal, PanelMetrics.contentInset)
            .padding(.bottom, Space.item)
            footer
        }
        .frame(width: QuitPromptMetrics.width)
        .scoopedPanel()
        .background(SheetKeyEventMonitor(onKeyDown: model.handle))
    }

    private var footer: some View {
        FlankedRule {
            HStack(spacing: Space.section) {
                Button("Cancel") { model.press(.cancel) }
                    .buttonStyle(OutlineButtonStyle(width: QuitPromptMetrics.buttonWidth))
                    .settingsControlCursor(model.focus == .cancel)
                Button("Discard") { model.press(.discard) }
                    .buttonStyle(DangerButtonStyle(width: QuitPromptMetrics.buttonWidth))
                    .settingsControlCursor(model.focus == .discard)
                Button("Save all") { model.press(.saveAll) }
                    .buttonStyle(GoldButtonStyle(width: QuitPromptMetrics.buttonWidth))
                    .settingsControlCursor(model.focus == .saveAll)
            }
        }
        .disabled(model.saving)
        .padding(.horizontal, PanelMetrics.contentInset)
        .padding(.top, Space.item)
        .padding(.bottom, Space.section)
    }
}
