import AppKit
import Combine
import QuestmasterCore
import SwiftUI

@MainActor
final class SettingsSheetPresenter: ObservableObject {
    @Published var presentation: SettingsSheetPresentation?
    /// Held here, not by a sheet, so unsaved instructions survive closing Settings.
    private var instructionsEditors: InstructionsEditorStore?
    /// The sheet Quit raises while instructions have unsaved text, shown by the dock over whatever else is open.
    @Published private(set) var quitPrompt: QuitPromptModel?

    /// Whether Quit has to ask: some instructions slot has unsaved text.
    func hasUnsavedInstructions(projects: [InstructionsProjectRef]) -> Bool {
        guard let instructionsEditors else {
            return false
        }
        return !InstructionsDrafts.dirtySlots(instructionsEditors.states, projects: projects).isEmpty
    }

    /// Asks what to do with the unsaved instructions. `reply` answers the quit (true quits); `reopen` is called after it with the
    /// first slot Save all could not save, so Settings can open on it.
    func askBeforeQuit(
        projects: [InstructionsProjectRef],
        reply: @escaping (Bool) -> Void,
        reopen: @escaping (DirtyInstructionsSlot) -> Void
    ) {
        guard let store = instructionsEditors, quitPrompt == nil else {
            reply(true)
            return
        }
        let slots = InstructionsDrafts.dirtySlots(store.states, projects: projects)
        let model = QuitPromptModel(slots: slots) { _ in }
        quitPrompt = model
        model.setDecision { [weak self, weak model] button in
            guard let self, let model else {
                return
            }
            switch button {
            case .cancel:
                self.quitPrompt = nil
                reply(false)
            case .discard:
                self.quitPrompt = nil
                reply(true)
            case .saveAll:
                model.saving = true
                store.saveAll(slots.map(\.slot)) { [weak self] in
                    self?.quitPrompt = nil
                    switch InstructionsDrafts.afterSaveAll(store.states, projects: projects) {
                    case .terminate:
                        reply(true)
                    case .reopen(let failed):
                        reply(false)
                        reopen(failed)
                    }
                }
            }
        }
    }

    func present(
        mutationClient: ServeMutationSending,
        modelClient: ServeModelSuggesting?,
        effortClient: ServeReasoningEffortSuggesting?,
        runtime: RuntimeStore,
        openTmuxConfig: @escaping TmuxSettingsPageModel.EditorOpening = { _, completion in completion(.failure(ArtifactExternalOpenError.missingSession)) },
        landingOn landing: InstructionsSlot? = nil
    ) {
        if instructionsEditors == nil {
            instructionsEditors = InstructionsEditorStore(runtime: runtime, client: mutationClient)
        }
        presentation = SettingsSheetPresentation(
            mutationClient: mutationClient,
            modelClient: modelClient,
            effortClient: effortClient,
            runtime: runtime,
            instructionsEditors: instructionsEditors,
            openTmuxConfig: openTmuxConfig,
            landing: landing
        )
    }

    func dismiss() {
        presentation = nil
    }
}

struct SettingsSheetPresentation: Identifiable {
    let id = UUID()
    let mutationClient: ServeMutationSending
    let modelClient: ServeModelSuggesting?
    let effortClient: ServeReasoningEffortSuggesting?
    /// The projects the Projects section lists, and where its rows follow each snapshot.
    let runtime: RuntimeStore
    /// The instructions editors, kept across openings of Settings so unsaved text survives. A sheet made without one keeps its own.
    var instructionsEditors: InstructionsEditorStore?
    var openTmuxConfig: TmuxSettingsPageModel.EditorOpening = { _, completion in completion(.failure(ArtifactExternalOpenError.missingSession)) }
    /// A slot to open on: its page, with the keys on its field (a failed Save all at quit).
    var landing: InstructionsSlot?
}

extension SettingsSection {
    /// The sidebar's label. Only the sidebar's own entries are labelled: a project's page sits under Projects.
    var title: String {
        switch self {
        case .agents:
            return "Agents"
        case .projects, .project:
            return "Projects"
        case .instructions:
            return "Instructions"
        case .tmux:
            return "Tmux"
        case .daemon:
            return "Daemon"
        case .display:
            return "Display"
        }
    }

    var icon: AppIcon {
        switch self {
        case .agents:
            return .settingsModelsBrain
        case .projects, .project:
            return .settingsProjectsFolder
        case .instructions:
            return .artifactMarkdownNotebook
        case .tmux:
            return .discShellTerminal
        case .daemon:
            return .settingsCog
        case .display:
            return .artifactImagePortrait
        }
    }
}

/// Settings: a sheet that follows its window (`SettingsSheetLayout`): 71% of its window's width and 88% of its height, at least 1000 x 760. The sidebar's
/// pages are pill tabs in four labelled groups (`SettingsSidebar.groups`), 200 wide; the selected page is a column up to 800 wide,
/// centred in the space beside it. Every page is built from `SettingsPieces`.
struct SettingsSheetView: View {
    @StateObject private var model: SettingsSheetModel
    @Environment(\.modalRoom) private var room

    init(presentation: SettingsSheetPresentation, dismiss: @escaping () -> Void) {
        _model = StateObject(wrappedValue: SettingsSheetModel(presentation: presentation, dismiss: dismiss))
    }

    var body: some View {
        let layout = SettingsSheetLayout(room: room)
        ModalSheetScaffold(
            title: "Settings",
            errorMessage: model.visibleError
        ) {
            HStack(alignment: .top, spacing: SettingsMetrics.columnSpacing) {
                sidebar
                sectionColumn
                    .frame(width: layout.pageAreaWidth, alignment: .top)
            }
            .padding(.horizontal, SettingsMetrics.inset)
            // Greedy on height so this area absorbs the sheet's fixed footprint and the content stays pinned to the top.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .environment(\.settingsColumnWidth, layout.columnWidth)
        .frame(width: layout.sheetSize.width, height: layout.sheetSize.height)
        .scoopedPanel()
        .background(FocusSink(nonce: model.sinkNonce))
        .background(SheetKeyEventMonitor(onKeyDown: model.handle))
        .onAppear { model.present() }
        .onDisappear { model.disappear() }
    }

    /// A section's icon in its tab's icon square, at `sectionIconSide`.
    private func sectionImage(_ section: SettingsSection, tint: NSColor) -> NSImage? {
        section.icon.image(glyphSide: SettingsMetrics.sectionIconSide, canvasSide: PillTabMetrics.iconSide, tint: tint)
    }

    /// The sidebar's groups in order, each a small meta label over its tabs. A project's page is open under Projects, which stays
    /// selected while it is.
    private var sidebar: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: SettingsMetrics.sidebarTabSpacing) {
                    ForEach(Array(SettingsSidebar.groups.enumerated()), id: \.element.title) { index, group in
                        Text(group.title)
                            .font(AppFonts.settingsSidebarGroup.swiftUI)
                            .foregroundStyle(AppPalette.textMeta.swiftUI)
                            .padding(.leading, SettingsMetrics.sidebarGroupLabelInset)
                            .padding(.top, index == 0 ? SettingsMetrics.sidebarFirstLabelTop : SettingsMetrics.sidebarGroupGap)
                        ForEach(group.pages, id: \.self) { page in
                            sidebarTab(page)
                                .id(page)
                        }
                    }
                }
                .frame(width: SettingsMetrics.sidebarWidth, alignment: .topLeading)
            }
            .onChange(of: model.section) { _, next in
                reader.scrollTo(next.sidebarPage)
            }
        }
        .frame(width: SettingsMetrics.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func sidebarTab(_ page: SettingsSection) -> some View {
        let selected = page == model.section.sidebarPage
        let look: OutlineLook = selected ? .tabSelected : .tabRest
        let title = page.title
        return PillTab(
            title: title,
            icon: sectionImage(page, tint: look.label.color),
            look: look,
            selected: selected,
            help: "\(title) settings",
            accessibilityLabel: "Settings section \(title)",
            badge: model.sidebarBadge(for: page),
            marked: model.sidebarMark(for: page),
            size: .large
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectSection(page) }
    }

    private var sectionColumn: some View {
        Group {
            switch model.section {
            case .agents:
                agentsColumn
            case .projects:
                SettingsProjectsView(model: model.projects)
            case .project:
                ProjectSettingsView(model: model.projectSettings, onBack: { model.leaveProjectPage() })
            case .instructions:
                InstructionsPageView(model: model.instructionsPage)
            case .tmux:
                TmuxSettingsView(model: model.tmux)
            case .daemon:
                DaemonSettingsView(model: model.daemon)
            case .display:
                DisplaySettingsView(model: model)
            }
        }
        .settingsColumnFrame()
    }

    /// Session health, which every agent shares, then the agent tabs with the selected agent's switch and its role defaults.
    private var agentsColumn: some View {
        SettingsPage(scrollID: model.agentsScrollID) {
            SettingsPageHeader(title: "Agents", subtitle: "Which agents can launch, and the model each role starts with.")
            SessionHealthSection(model: model)
            SettingsGroup(title: "Per agent", scope: "Availability and defaults") {
                PillTabRow(
                    tabs: model.state.agents.map { agent in
                        var tab = PillTabRow<String>.Tab.agent(agent)
                        tab.badge = model.isAvailabilityLoaded && !model.isAgentEnabled(agent) ? "off" : nil
                        return tab
                    },
                    selectedID: model.state.selectedAgent,
                    // The sheet's tab keys drive these tabs, so they always have keyboard focus.
                    focused: true,
                    size: .large,
                    onSelect: { agent in
                        if let index = model.state.agents.firstIndex(of: agent) {
                            model.selectTab(index)
                        }
                    }
                )
                .settingsContentInset()
                .padding(.top, SettingsMetrics.rowPadding)
                .padding(.bottom, Space.row)
                availabilityRow
                    .id(AgentsScrollTarget.switch)
                roleDefaults
                    .id(AgentsScrollTarget.defaults)
            }
        }
        .environment(\.formFieldHeight, SettingsMetrics.fieldHeight)
        .floatingDropdownHost()
    }

    private var availabilityRow: some View {
        let agent = model.state.selectedAgent
        let agentName = AgentKind.displayName(for: agent)
        return SettingsRow(
            title: "Enabled",
            description: model.availabilityStatusMessage(for: agent),
            cursor: model.isAvailabilityToggleFocused(for: agent)
        ) {
            Toggle("Enable \(agentName)", isOn: Binding(
                get: { model.isAgentEnabled(agent) },
                set: { model.setAgentEnabled(agent, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(SettingsSwitchStyle())
            .settingsSwitchFocusRing(model.isAvailabilityToggleFocused(for: agent))
            .accessibilityLabel("Enable \(agentName)")
            .accessibilityValue(model.availabilityAccessibilityValue(for: agent))
            .accessibilityHint(model.state.workerOnlyAgents.contains(agent)
                ? "Turning this off blocks launches. Running sessions stay available."
                : "Turning this off hides \(agentName) from New Session and blocks launches. Running sessions stay available.")
            .disabled(!model.isAvailabilityLoaded || model.isSavingAvailability(for: agent) || model.isAvailabilityUnverified(for: agent))
        }
    }

    /// The role defaults, one block per role, stacked: the role's name, then its Model and Reasoning effort rows with a field
    /// each. The roles carry no colour.
    private var roleDefaults: some View {
        let agent = model.state.selectedAgent
        let dimmed = model.isAvailabilityLoaded && !model.canUseAvailability(for: agent)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(model.state.selectedRoles, id: \.self) { role in
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSubheading(text: role.capitalized)
                        .padding(.top, SettingsMetrics.rowPadding)
                    roleRow(role: role, field: .model, title: "Model", description: "The default \(role) model")
                    roleRow(role: role, field: .effort, title: "Reasoning effort", description: "The default \(role) reasoning effort")
                }
                .overlay(alignment: .top) { SettingsRule() }
            }
        }
        .opacity(dimmed ? Token.Opacity.dimmed : 1)
    }

    private func roleRow(role: String, field: RoleDefaultField, title: String, description: String) -> some View {
        SettingsRow(title: title, description: description, cursor: isRoleFieldFocused(role: role, field: field)) {
            roleField(role: role, field: field, title: title)
        }
    }

    private func isRoleFieldFocused(role: String, field: RoleDefaultField) -> Bool {
        !model.isAvailabilityToggleFocused(for: model.state.selectedAgent)
            && model.healthStop == nil
            && model.state.focusedRole == role
            && model.state.focusedField == field
    }

    private func roleField(role: String, field: RoleDefaultField, title: String) -> some View {
        let agent = model.state.selectedAgent
        let rowIndex = model.state.index(agent: agent, role: role)
        let row = rowIndex.map { model.state.rows[$0] }
        let isLoading = field == .model ? !(row?.hasResolvedModelOptions ?? false) : !(row?.hasResolvedEffortOptions ?? false)
        let focused = isRoleFieldFocused(role: role, field: field)
        let unavailable = !model.canUseAvailability(for: agent)
        let disabled = model.isAvailabilityLoaded && unavailable
        let waiting = !model.isAvailabilityLoaded || (!unavailable && isLoading)
        return Group {
            if waiting {
                SettingsSkeletonControl()
            } else if disabled {
                SettingsSavedDefaultControl(
                    saved: model.savedDefault(agent: agent, role: role, field: field),
                    accessibilityLabel: "\(role) \(title)"
                )
            } else {
                FormTextField(
                    text: Binding(
                        get: { model.state.text(role: role, field: field) },
                        set: { model.typePickerText($0, role: role, field: field) }
                    ),
                    placeholder: "Not configured",
                    focusNonce: model.focusNonce(role: role, field: field),
                    focused: focused,
                    resting: field == .model ? model.state.restingModel(role: role) : nil,
                    onFocusChanged: { editing in
                        if editing { model.search(role: role, field: field) }
                    }
                )
                .accessibilityLabel("\(role) \(title)")
                .floatingDropdown(focused && model.state.showsPickerSuggestions ? SuggestionDropdown(
                    models: model.state.pickerSuggestions,
                    highlightedIndex: model.state.pickerWindow.visibleHighlightIndex,
                    onSelect: { model.pickSuggestion(visibleRow: $0) }
                ) : nil)
            }
        }
        .frame(width: SettingsMetrics.fieldWidth, height: SettingsMetrics.fieldHeight)
    }
}

/// What the Agents page brings into view as the keys move.
enum AgentsScrollTarget: Hashable {
    case `switch`
    case defaults
}

/// A saved value remains readable when its agent is disabled, while avoiding
/// a focusable field or suggestion list.
private struct SettingsSavedDefaultControl: View {
    let saved: SessionModelOption?
    let accessibilityLabel: String

    var body: some View {
        NameDetailText(
            name: saved?.label ?? "Not configured",
            detail: saved?.detail,
            nameColor: saved == nil ? AppPalette.textMeta : AppPalette.textBody,
            detailColor: AppPalette.textMeta
        )
        .alignmentGuide(.top) { $0[.firstTextBaseline] - FormFieldMetrics.baseline(forHeight: SettingsMetrics.fieldHeight) }
        .padding(.horizontal, FormFieldMetrics.textInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fieldChrome(focused: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(saved?.id ?? "Not configured")
    }
}

/// A ghost of the picker, shown in its place until its options resolve: the picker's own field chrome around a ghost of
/// its value, breathing as the other skeletons do (`SkeletonPulse`).
private struct SettingsSkeletonControl: View {
    var body: some View {
        SkeletonPulse(from: SettingsMetrics.skeletonPulseFrom, to: SettingsMetrics.skeletonPulseTo) {
            SkeletonBar(width: SettingsMetrics.skeletonValueWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .fieldChrome(focused: false)
        }
    }
}
