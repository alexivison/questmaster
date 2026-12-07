import AppKit
import Combine
import QuestmasterCore
import SwiftUI

@MainActor
final class TmuxSettingsPageModel: ObservableObject {
    typealias EditorOpening = (String, @escaping (Result<Void, Error>) -> Void) -> Void

    @Published var details: TmuxSettingsModel?
    @Published var checkResult: TmuxConfigCheck?
    @Published var operationErrors: [String] = []
    @Published var message: String?
    @Published var errorMessage: String?
    @Published var isBusy = false

    private let mutationClient: ServeMutationSending
    private let openEditor: EditorOpening
    private var hasLoaded = false

    init(mutationClient: ServeMutationSending, openEditor: @escaping EditorOpening) {
        self.mutationClient = mutationClient
        self.openEditor = openEditor
    }

    func loadIfNeeded() {
        guard !hasLoaded, details == nil else { return }
        hasLoaded = true
        refresh()
    }

    func refresh() {
        mutationClient.send(ServeMutationRequest(method: "tmux.config")) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let ack):
                    do {
                        let status = try ack.decoded(TmuxConfigStatus.self)
                        self.details = TmuxSettingsModel(status: status)
                        self.errorMessage = nil
                    } catch {
                        self.hasLoaded = false
                        self.errorMessage = error.localizedDescription
                    }
                case .failure(let error):
                    self.hasLoaded = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func moveFocus(_ delta: Int) {
        details?.moveFocus(delta)
    }

    /// Opening the page puts the highlight on its first action that can run: Restart waits for an empty server.
    func showFirstAction() {
        guard let details, let first = TmuxSettingsAction.allCases.first(where: details.canPerform) else { return }
        self.details?.focus(first)
    }

    func performFocused() {
        guard let action = details?.focusedAction else { return }
        perform(action)
    }

    func perform(_ action: TmuxSettingsAction) {
        guard let details, details.canPerform(action), !isBusy else { return }
        self.details?.focus(action)
        errorMessage = nil
        message = nil
        checkResult = nil
        operationErrors = []
        switch action {
        case .openEditor:
            isBusy = true
            openEditor(details.status.config) { [weak self] result in
                DispatchQueue.main.async {
                    self?.isBusy = false
                    if case .failure(let error) = result { self?.errorMessage = error.localizedDescription }
                }
            }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: details.status.config)])
        case .check:
            send("tmux.config.check") { [weak self] ack in
                let checked = try ack.decoded(TmuxConfigCheck.self)
                self?.checkResult = checked
                self?.message = checked.ok ? "Configuration is valid." : nil
            }
        case .reload:
            send("tmux.config.reload") { [weak self] ack in
                let result = try ack.decoded(TmuxConfigReload.self)
                self?.operationErrors = result.errors
                self?.message = result.errors.isEmpty ? "Configuration reloaded." : nil
                self?.refresh()
            }
        case .restart:
            send("tmux.server.restart") { [weak self] ack in
                let result = try ack.decoded(TmuxServerRestart.self)
                self?.message = result.restarted ? "Server restarted." : "Restart refused: \(result.sessions) sessions remain."
                self?.refresh()
            }
        }
    }

    private func send(_ method: String, completion: @escaping (ServeMutationAck) throws -> Void) {
        isBusy = true
        mutationClient.send(ServeMutationRequest(method: method)) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                do {
                    switch result {
                    case .success(let ack): try completion(ack)
                    case .failure(let error): throw error
                    }
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}

/// Settings > Tmux: the server's status first, then the config it loads. Each action is a stop (`TmuxSettingsAction`, in the order
/// drawn); its row or button takes the key cursor. A result shows beside the action that made it.
struct TmuxSettingsView: View {
    @ObservedObject var model: TmuxSettingsPageModel

    var body: some View {
        SettingsPage(scrollID: model.details?.focusedAction) {
            SettingsPageHeader(title: "Tmux", subtitle: "Questmaster's own tmux server and the config it loads.")
            if let details = model.details {
                serverGroup(details)
                configGroup(details)
                if let message = model.message {
                    SettingsFootnote(text: message)
                }
                if let error = model.errorMessage {
                    SettingsFootnote(text: error)
                }
            } else if let error = model.errorMessage {
                SettingsFootnote(text: error)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
    }

    private func serverGroup(_ details: TmuxSettingsModel) -> some View {
        SettingsGroup(title: "Server") {
            SettingsRow(
                description: details.statusDetail,
                cursor: details.focusedAction == .restart,
                label: {
                    HStack(spacing: Space.row) {
                        Circle()
                            .fill((details.status.running ? AppPalette.gitGreen : AppPalette.inert).swiftUI)
                            .frame(width: SettingsMetrics.statusDotDiameter, height: SettingsMetrics.statusDotDiameter)
                        Text(details.statusTitle)
                            .foregroundStyle(AppPalette.text.swiftUI)
                    }
                },
                control: { actionButton(.restart, title: "Restart", details: details) }
            )
            .id(TmuxSettingsAction.restart)
            if !details.canRestart {
                SettingsFootnote(text: details.restartCaption)
                    .padding(.bottom, SettingsMetrics.rowPadding)
            }
        }
    }

    private func configGroup(_ details: TmuxSettingsModel) -> some View {
        SettingsGroup(title: "Config") {
            SettingsRow(
                label: {
                    Text(details.status.config)
                        .textSelection(.enabled)
                        .foregroundStyle(AppPalette.text.swiftUI)
                        .lineLimit(1)
                        .truncationMode(.middle)
                },
                control: {
                    actionButton(.openEditor, title: "Open", details: details)
                    actionButton(.reveal, title: "Reveal", details: details)
                }
            )
            .id(TmuxSettingsAction.openEditor)
            notices(details)
            SettingsRow(
                title: "Check",
                description: "Validates the config without applying it.",
                divided: true,
                cursor: details.focusedAction == .check
            ) {
                if let result = checkResult {
                    Text(result)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(AppPalette.gitGreen.swiftUI)
                }
                actionButton(.check, title: "Check", details: details)
            }
            .id(TmuxSettingsAction.check)
            errors
            SettingsRow(
                title: "Reload",
                description: details.reloadCaption,
                divided: true,
                cursor: details.focusedAction == .reload
            ) {
                actionButton(.reload, title: "Reload", details: details)
            }
            .id(TmuxSettingsAction.reload)
        }
    }

    /// What the last Check found: "✓ Valid" for a good config. A bad one lists its errors under the row.
    private var checkResult: String? {
        guard let check = model.checkResult, check.ok else { return nil }
        return "\u{2713} Valid"
    }

    /// The warnings and the note under the config path, divided from it.
    @ViewBuilder
    private func notices(_ details: TmuxSettingsModel) -> some View {
        if details.showsEditedSinceStart || details.showsEnforcedPending || details.showsNewerTemplate {
            VStack(alignment: .leading, spacing: Space.row) {
                if details.showsEditedSinceStart {
                    SettingsNotice(kind: .warning) { Text("Edited since the server started. Reload to apply.") }
                }
                if details.showsEnforcedPending {
                    SettingsNotice(kind: .warning) { Text("A Questmaster settings change is pending.") }
                }
                if details.showsNewerTemplate {
                    SettingsNotice(kind: .info) {
                        Text("A newer built-in template exists. ")
                            + Text("qm tmux config template").foregroundColor(AppPalette.text.swiftUI)
                            + Text(" prints it.")
                    }
                }
            }
            .padding(.vertical, Space.row)
            .overlay(alignment: .top) { SettingsRule() }
        }
    }

    /// A failed check's or reload's errors, in the deleted red under the row that ran it.
    @ViewBuilder
    private var errors: some View {
        ForEach(Array((model.checkResult?.errors ?? model.operationErrors).enumerated()), id: \.offset) { _, error in
            Text(error)
                .textSelection(.enabled)
                .font(AppFonts.settingsDetail.swiftUI)
                .foregroundStyle(AppPalette.deleted.swiftUI)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Space.row)
        }
    }

    private func actionButton(_ action: TmuxSettingsAction, title: String, details: TmuxSettingsModel) -> some View {
        Button(title) { model.perform(action) }
            .buttonStyle(OutlineButtonStyle(compact: true))
            .disabled(!details.canPerform(action) || model.isBusy)
            .settingsControlCursor(details.focusedAction == action && (action == .openEditor || action == .reveal))
    }
}
