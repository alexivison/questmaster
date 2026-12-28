import QuestmasterCore
import SwiftUI

/// What the prompt box needs from the page. The field's view reads the store itself, so typing in the box redraws that view alone.
struct DashboardPromptBinding {
    let store: DashboardStore
    let modalDrawn: Bool
    /// Open Terminal's jump.
    let onJump: (String) -> Void
}

/// A master's prompt in the message field's place: the figure at the left, and to its right the header line, the question or plan and its
/// rows, numbered. No buttons. As tall as the field at least, as its content up to `DashboardLayout.promptMaxHeight`. Past that the question
/// or plan scrolls above the rows, with a fade while text lies below; rows too tall for the box scroll too, the outlined one in view.
/// It appears, resizes and goes at once.
struct DashboardPromptView: View {
    let box: DashboardPromptBox
    let binding: DashboardPromptBinding
    var figure: DashboardComposeFigure?
    /// The message field's height.
    let minimumHeight: CGFloat
    /// The pane's cursor is on the field's place.
    var isCursor = false

    private var store: DashboardStore { binding.store }
    private var hasKeys: Bool { store.navigator.promptHasKeys && !binding.modalDrawn }

    var body: some View {
        let slot = figure?.slot ?? DashboardFigureSlot(width: 0, height: 0)
        let padding = DashboardLayout.composeFigurePadding
        let leading = slot.width > 0 ? padding + CGFloat(slot.width) + DashboardLayout.composeFigureGap : padding
        DashboardPromptHeight(minimum: minimumHeight, maximum: DashboardLayout.promptMaxHeight) {
            content
                .padding(EdgeInsets(top: padding, leading: leading, bottom: padding, trailing: padding))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(alignment: .bottomLeading) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius)
                    .fill(AppPalette.window.swiftUI)
                    .contentShape(Rectangle())
                    .onTapGesture { store.focusPrompt() }
                if let figure, slot.width > 0 {
                    DashboardFigure(store: figure.store, sessionID: box.sessionID, slot: slot)
                        .id(box.sessionID)
                        .padding(.leading, padding + CGFloat(slot.figureOffset))
                        .padding(.bottom, padding)
                        .allowsHitTesting(false)
                }
            }
        }
        // A click that brings the window forward is on a box that has not been seen.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in store.windowCameForward() }
        .overlay {
            RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius)
                .strokeBorder(border.swiftUI, lineWidth: hasKeys ? Token.Size.hairline : Token.Size.divider)
                .allowsHitTesting(false)
        }
        .overlay {
            if isCursor {
                RoundedRectangle(cornerRadius: FormFieldMetrics.cornerRadius)
                    .inset(by: Token.Size.divider)
                    .strokeBorder(OutlineLook.fieldFocused.border.color.swiftUI, lineWidth: Token.Size.divider)
                    .allowsHitTesting(false)
            }
        }
    }

    private var border: NSColor {
        box.isSending ? OutlineLook.fieldDisabled.border.color : TrackerRenderer.color(for: .blocked)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Space.item) {
            header
                .contentShape(Rectangle())
                .onTapGesture { store.focusPrompt() }
            DashboardPromptSplit {
                ListScrollView(fadesTopWhileScrolled: true) {
                    text
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DashboardPaneScroller(request: store.navigator.promptScroll))
                        .contentShape(Rectangle())
                        // Beside the text's own selection, which would keep the click to itself.
                        .simultaneousGesture(TapGesture().onEnded { store.focusPrompt() })
                }
                ScrollViewReader { proxy in
                    ListScrollView(fadesTopWhileScrolled: true) {
                        rows
                    }
                    .onChange(of: box.rows.first(where: \.isCursor)?.index, initial: true) { _, index in
                        if let index {
                            proxy.scrollTo(index)
                        }
                    }
                }
            }
            // Another prompt or question reads from its start.
            .id("\(box.sessionID)-\(box.promptID)-\(box.questionIndex)")
            if let refusal = box.refusal {
                DashboardComposeStatusLine(outcome: refusal)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The question and its description, or the plan or tool call: what the rows answer.
    @ViewBuilder
    private var text: some View {
        if !box.plan.isEmpty {
            // One text, so a selection runs across the whole plan.
            Text(planText)
                .font(AppFonts.chat.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if box.markdown.isEmpty {
            VStack(alignment: .leading, spacing: Space.item) {
                if !box.text.isEmpty {
                    line(box.text, AppPalette.textBody)
                }
                if !box.detail.isEmpty {
                    line(box.detail, AppPalette.textMeta)
                }
            }
        } else {
            DashboardChatMarkdown(text: box.markdown, role: .user)
        }
    }

    /// The plan's source, nothing rendered: headings bold, code on the code ground.
    private var planText: AttributedString {
        box.plan.reduce(into: AttributedString()) { text, run in
            var piece = AttributedString(run.text)
            switch run.style {
            case .heading: piece.font = AppFonts.chatName.swiftUI
            case .code: piece.backgroundColor = AppPalette.panel.swiftUI
            case .body: break
            }
            text.append(piece)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(box.rows) { row in
                rowView(row).id(row.index)
            }
        }
        .allowsHitTesting(!box.isSending)
    }

    /// The click being handled, as the system counts it. AppKit raises when asked this of any other event.
    private var currentClickCount: Int {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown else {
            return 1
        }
        return event.clickCount
    }

    /// Whether the key being handled is held down, which the text system's commands do not say.
    private var isKeyRepeat: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else {
            return false
        }
        return event.isARepeat
    }

    private var header: some View {
        HStack(spacing: Space.item) {
            DashboardBracketTag(label: box.tag, color: TrackerRenderer.color(for: .blocked), font: AppFonts.chatName)
            // A tool's long name wraps: what is approved is never cut.
            Text(box.header)
                .font(AppFonts.chatName.swiftUI)
                .foregroundStyle(AppPalette.textBody.swiftUI)
                .fixedSize(horizontal: false, vertical: true)
            if let position = box.position {
                Text(position)
                    .font(AppFonts.chat.swiftUI)
                    .foregroundStyle(AppPalette.textMeta.swiftUI)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            TrackerElapsedTime(clock: .since(box.askedAt)) { time in
                if !time.isEmpty {
                    Text("waiting \(time)")
                        .font(AppFonts.chatTime.swiftUI)
                        .foregroundStyle(AppPalette.chatTime.swiftUI)
                        .fixedSize()
                }
            }
        }
    }

    private func line(_ text: String, _ color: NSColor) -> some View {
        Text(text)
            .font(AppFonts.chat.swiftUI)
            .foregroundStyle(color.swiftUI)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func rowView(_ row: DashboardPromptRow) -> some View {
        let outlined = row.isCursor && hasKeys
        let rest = DashboardLook.row(isCursor: outlined, isShown: outlined || row.isPicked, areaFocused: hasKeys)
        let look = box.isSending ? rest.dimmed : rest
        let content = HStack(alignment: row.kind == .text ? .center : .firstTextBaseline, spacing: Space.item) {
            line(marker(row), look.meta.color)
            switch row.kind {
            case .text:
                textRow(row)
            case .option, .openTerminal:
                VStack(alignment: .leading, spacing: 0) {
                    line(row.label, look.text.color)
                        .fontWeight(.bold)
                    if !row.detail.isEmpty {
                        Text(row.detail)
                            .font(AppFonts.dashboardChat.swiftUI)
                            .foregroundStyle(look.meta.color.swiftUI)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, Space.item)
        .padding(.vertical, Space.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        let click = {
            // What the row was drawn for, so a click cannot act on a prompt that has taken its place.
            let action = store.clickPromptRow(row.index, promptID: box.promptID, questionIndex: box.questionIndex, clickCount: currentClickCount)
            if case .jump(let target) = action {
                binding.onJump(target)
            }
        }
        return Group {
            if row.kind == .text {
                // Behind the field, which takes its own clicks and keeps its caret where they land.
                content.background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: click) }
            } else {
                content.contentShape(Rectangle()).onTapGesture(perform: click)
            }
        }
        .stateRow(look, cornerRadius: FormFieldMetrics.cornerRadius)
    }

    /// The row's number, behind its tick where the question takes several.
    private func marker(_ row: DashboardPromptRow) -> String {
        if let ticked = row.ticked {
            return "\(ticked ? "[x]" : "[ ]") \(row.number)"
        }
        // The text row's number stands under the options' numbers.
        return box.rows.contains { $0.ticked != nil } ? "    \(row.number)" : "\(row.number)"
    }

    private func textRow(_ row: DashboardPromptRow) -> some View {
        let sessionID = box.sessionID
        return FormTextField(
            text: Binding(get: { box.typed }, set: { store.setPromptText($0, sessionID: sessionID) }),
            placeholder: row.label,
            focusNonce: store.prompts.textFocusRequest,
            focused: box.isEditingText,
            focusesOnAppear: box.isEditingText,
            onFocusChanged: { store.promptTextFocusChanged($0, sessionID: sessionID) },
            onCommand: { store.promptTextKey($0, isRepeat: isKeyRepeat, sessionID: sessionID) }
        )
        .environment(\.formFieldHeight, ControlHeight.control)
    }
}

/// The prompt's text over its rows, sharing the height as `DashboardPromptSizing.split` says. Offered nothing, it asks for its rows alone:
/// that is what the box cannot do without.
private struct DashboardPromptSplit: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let ideal = heights(subviews, width: width)
        let total = ideal.text + Space.item + ideal.rows
        let height = proposal.height.map { min(total, max($0, Space.item + ideal.rows)) } ?? total
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let ideal = heights(subviews, width: bounds.width)
        let share = DashboardPromptSizing.split(
            text: ideal.text, rows: ideal.rows, available: bounds.height - Space.item, minText: DashboardLayout.promptMinTextHeight
        )
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: share.text))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + share.text + Space.item),
            proposal: ProposedViewSize(width: bounds.width, height: share.rows)
        )
    }

    private func heights(_ subviews: Subviews, width: CGFloat) -> (text: CGFloat, rows: CGFloat) {
        let proposal = ProposedViewSize(width: width, height: nil)
        return (subviews[0].sizeThatFits(proposal).height, subviews[1].sizeThatFits(proposal).height)
    }
}

/// As tall as `DashboardPromptSizing.boxHeight` says; what does not fit is the content's to scroll.
private struct DashboardPromptHeight: Layout {
    let minimum: CGFloat
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        func height(_ offered: CGFloat?) -> CGFloat {
            subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: offered)).height ?? 0
        }
        return CGSize(width: width, height: DashboardPromptSizing.boxHeight(
            content: height(nil), floor: height(0), field: minimum, maximum: maximum, proposed: proposal.height
        ))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
