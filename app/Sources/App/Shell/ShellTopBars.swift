import AppKit
import Observation
import QuestmasterCore
import SwiftUI

/// SwiftUI top bar for the dock pane plus the small `@Observable` model the AppKit wrapper
/// pushes into. The wrapper (`ShellPaneContainers.swift`) keeps its public update methods and
/// writes to this model; the view re-renders reactively and forwards taps through the wrapper's
/// closures. Dock chrome decisions come from Core (`ShellChrome`); this layer only renders and
/// routes events. The terminal's own chrome is the action bar header (`app/Sources/App/ActionBar`).

@Observable
final class DockChromeModel {
    var topBar: DockTopBarModel
    /// Whether the panel is refreshing what it lists, shown as the spinner beside its title. A closure, so the bar's body
    /// tracks the store behind it.
    let isRefreshing: () -> Bool
    /// Whether the Worker Log shows the full transcript, which the Full transcript button draws filled. A closure, as
    /// `isRefreshing` is, so the bar's body tracks the store behind it.
    let isFullTranscript: () -> Bool

    init(
        topBar: DockTopBarModel = .make(
            mode: .artifacts,
            artifactRoute: .list,
            artifactTitle: nil,
            logAttached: false
        ),
        isRefreshing: @escaping () -> Bool = { false },
        isFullTranscript: @escaping () -> Bool = { false }
    ) {
        self.topBar = topBar
        self.isRefreshing = isRefreshing
        self.isFullTranscript = isFullTranscript
    }
}

private extension View {
    /// Centres the bar's icon buttons on the line artifacts.svg draws them on. An offset, not padding: the buttons
    /// would otherwise reach past the bar's bottom and make it taller.
    func dockTopBarIcons() -> some View {
        frame(height: ChromeMetrics.iconHeight)
            .frame(maxHeight: .infinity)
            .offset(y: ShellMetrics.dockTopBarIconCentre - ShellMetrics.dockTopBarHeight / 2)
    }
}

struct DockTopBar: View {
    let model: DockChromeModel
    let onBack: (DockTopBarModel.Back) -> Void
    let onCopyArtifactPath: () -> Void
    let onRefreshArtifact: () -> Void
    let onToggleLogFilter: () -> Void
    let onToggleFullTranscript: () -> Void
    /// A click on the bar that isn't on one of its buttons: it ends the log filter's dropdown, as one on the feed does.
    let onDismissLogFilter: () -> Void
    let onHideDock: () -> Void

    var body: some View {
        let topBar = model.topBar
        Group {
            if let back = topBar.back {
                viewerBar(topBar, back: back)
            } else {
                listBar(topBar)
            }
        }
        .padding(.horizontal, ShellMetrics.dockTopBarHorizontalInset)
        .frame(maxWidth: .infinity)
        .frame(height: ShellMetrics.dockTopBarHeight)
        .background(AppPalette.panel.swiftUI)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismissLogFilter)
        // The pane sits under the full-size-content titlebar; ignore its safe area so the bar fills its frame instead of
        // being inset downward. Its title is laid out in that frame, so it sits where it does with no titlebar.
        .ignoresSafeArea()
    }

    private func listBar(_ topBar: DockTopBarModel) -> some View {
        ZStack {
            HStack(spacing: Space.item) {
                Color.clear.frame(width: ChromeMetrics.iconWidth, height: 1)
                Spacer(minLength: 0)
                if topBar.showsLogFilter {
                    ChromeIconButton(
                        glyph: .icon(.dockTranscriptBook),
                        accessibilityLabel: "Full transcript",
                        tooltip: "Full transcript (\(Keymap.badgeCharacter(for: .toggleTranscript) ?? ""))",
                        filled: model.isFullTranscript(),
                        action: onToggleFullTranscript
                    )
                    ChromeIconButton(
                        glyph: .icon(.dockFilterFunnel),
                        accessibilityLabel: "Filter Worker Log",
                        tooltip: "Filter Worker Log (\(Keymap.badgeCharacter(for: .toggleFilterMenu) ?? ""))",
                        action: onToggleLogFilter
                    )
                }
                ChromeIconButton(glyph: .icon(.dockCloseCross), accessibilityLabel: "Close Dock", action: onHideDock)
            }
            .dockTopBarIcons()
            if let title = topBar.title {
                PanelTitle(text: title)
                    .overlay(alignment: .trailing) { refreshSpinner }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, ChromeMetrics.iconWidth + Space.item)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The refresh mark: the working spinner `Space.item` past the title's end, centred on the bar's icon line, where it
    /// takes no room, so the centred title doesn't move when it comes and goes. Nothing is drawn, or running, otherwise.
    @ViewBuilder
    private var refreshSpinner: some View {
        if model.isRefreshing() {
            SpinnerRingView(stroke: ShellMetrics.dockTopBarSpinnerStroke)
                .frame(width: ShellMetrics.dockTopBarSpinnerSize, height: ShellMetrics.dockTopBarSpinnerSize)
                .offset(x: ShellMetrics.dockTopBarSpinnerSize + Space.item)
        }
    }

    private func viewerBar(_ topBar: DockTopBarModel, back: DockTopBarModel.Back) -> some View {
        HStack(spacing: Space.item) {
            ChromeIconButton(glyph: .icon(.dockBackArrow), accessibilityLabel: backLabel(back)) {
                onBack(back)
            }
            .dockTopBarIcons()

            if let title = topBar.title {
                PanelTitle(text: title)
                    .layoutPriority(1)
                    .frame(maxWidth: .infinity)
            }

            HStack(spacing: Space.item) {
                if topBar.showArtifactActions {
                    ChromeIconButton(
                        glyph: .icon(.dockCopyPapers),
                        accessibilityLabel: "Copy artifact path",
                        tooltip: "Copy artifact path (⇧\(Keymap.badgeCharacter(for: .copyPath) ?? ""))",
                        action: onCopyArtifactPath
                    )
                    ChromeIconButton(glyph: .icon(.dockRefreshCycle), accessibilityLabel: "Refresh artifact", action: onRefreshArtifact)
                }
                ChromeIconButton(glyph: .icon(.dockCloseCross), accessibilityLabel: "Close Dock", action: onHideDock)
            }
            .dockTopBarIcons()
        }
    }

    private func backLabel(_ back: DockTopBarModel.Back) -> String {
        switch back {
        case .artifactList: return "Back to artifacts"
        }
    }
}
