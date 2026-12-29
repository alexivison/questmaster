import Combine
import QuestmasterCore
import SwiftUI

@MainActor
final class DaemonSettingsPageModel: ObservableObject {
    @Published private(set) var details: DaemonSettingsModel?

    private let mutationClient: ServeMutationSending

    init(mutationClient: ServeMutationSending) {
        self.mutationClient = mutationClient
    }

    /// Asks the daemon each time the page opens. The reply reports the last polls and starts none.
    func refresh() {
        mutationClient.send(ServeMutationRequest(method: "status")) { [weak self] result in
            DispatchQueue.main.async {
                do {
                    self?.details = DaemonSettingsModel(status: try result.get().decoded(DaemonStatus.self))
                } catch {
                    self?.details = DaemonSettingsModel(failure: error.localizedDescription)
                }
            }
        }
    }
}

/// Settings > Daemon: whether the daemon runs and since when, then how its pull request polling goes per host. It only shows, so
/// it has no key stops.
struct DaemonSettingsView: View {
    @ObservedObject var model: DaemonSettingsPageModel

    var body: some View {
        SettingsPage {
            SettingsPageHeader(title: "Daemon", subtitle: "Questmaster's background process and its pull request polling.")
            if let details = model.details {
                SettingsGroup(title: "Process") {
                    statusRow(details.statusTitle, detail: details.statusDetail, dot: details.isRunning ? AppPalette.gitGreen : AppPalette.inert)
                }
                if details.isRunning {
                    pollingGroup(details)
                }
            }
        }
        .settingsColumnFrame()
    }

    private func pollingGroup(_ details: DaemonSettingsModel) -> some View {
        SettingsGroup(title: "Pull request polling") {
            if let note = details.pollingNote {
                SettingsFootnote(text: note)
                    .padding(.vertical, SettingsMetrics.rowPadding)
            }
            ForEach(Array(details.hosts.enumerated()), id: \.element.host) { index, host in
                statusRow(host.host, detail: host.detail, dot: host.isFailing ? AppPalette.deleted : AppPalette.gitGreen, divided: index > 0)
                if let error = host.error {
                    Text(error)
                        .textSelection(.enabled)
                        .font(AppFonts.settingsDetail.swiftUI)
                        .foregroundStyle(AppPalette.deleted.swiftUI)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsContentInset()
                        .padding(.bottom, Space.row)
                }
            }
        }
    }

    private func statusRow(_ title: String, detail: String, dot: NSColor, divided: Bool = false) -> some View {
        SettingsRow(
            description: detail,
            divided: divided,
            label: {
                HStack(spacing: Space.row) {
                    Circle()
                        .fill(dot.swiftUI)
                        .frame(width: SettingsMetrics.statusDotDiameter, height: SettingsMetrics.statusDotDiameter)
                    Text(title)
                }
            },
            control: { EmptyView() }
        )
    }
}
