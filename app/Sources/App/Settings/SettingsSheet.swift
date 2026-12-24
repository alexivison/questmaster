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

    /// For the render previews, which open the sheet already in a state (a section, arrange mode).
    init(model: SettingsSheetModel) {
        _model = StateObject(wrappedValue: model)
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
            .accessibilityHint("Turning this off hides \(agentName) from New Session and blocks launches. Running sessions stay available.")
            .disabled(!model.isAvailabilityLoaded || model.isSavingAvailability(for: agent) || model.isAvailabilityUnverified(for: agent))
        }
    }

    /// The role defaults, one block per role, stacked: the role's name, then its Model and Reasoning effort rows with a field
    /// each. The roles carry no colour.
    private var roleDefaults: some View {
        let agent = model.state.selectedAgent
        let dimmed = model.isAvailabilityLoaded && !model.canUseAvailability(for: agent)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(RoleDefaultsSettingsModel.roles, id: \.self) { role in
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
            && RoleDefaultsSettingsModel.roles[model.state.focusedRoleIndex] == role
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

private struct AgentAvailabilitySetAck: Decodable {
    let agent: String
    let enabled: Bool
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

@MainActor
final class SettingsSheetModel: ObservableObject {
    @Published var state = RoleDefaultsSettingsModel()
    @Published var section = SettingsSection.agents
    @Published var errorMessage: String?
    @Published private(set) var availability: AgentAvailability?
    @Published private var availabilityToggleRequestIDs: [String: Int] = [:]
    @Published private var availabilityUnverifiedAgents: Set<String> = []
    @Published private(set) var focusNonces: [String: [RoleDefaultField: Int]] = [:]
    @Published private(set) var sinkNonce = 0
    @Published private(set) var reviewerCommand: String
    /// The Display page's focused stop: one sprite size, or the reviewer command, which is typed into only while `reviewerEditing`.
    @Published private(set) var displayStop = DisplayStop.sprite(.attached)
    @Published private(set) var reviewerEditing = false
    @Published private(set) var reviewerFocusNonce = 0
    /// The Models page's Session health stop that has the keys, if one does. No agent field or the agent switch does then.
    @Published private(set) var healthStop: HealthStop? = .limit
    @Published private var spriteSizes: [TrackerSpriteSetting: TrackerSpriteSize]
    let projects: SettingsProjectsModel
    let projectSettings: ProjectSettingsModel
    let instructionsPage: InstructionsPageModel
    let health: SessionHealthSettingsModel
    let tmux: TmuxSettingsPageModel
    /// The instructions editors, held by the presenter across openings: the sidebar's gold dots read their drafts.
    private let instructionsStore: InstructionsEditorStore
    /// The pages' changes redraw the sheet too, since its error row belongs to the sheet.
    private var childChanges: [AnyCancellable] = []

    private let mutationClient: ServeMutationSending
    private let modelClient: ServeModelSuggesting?
    private let effortClient: ServeReasoningEffortSuggesting?
    private let dismiss: () -> Void

    /// Guards each row's in-flight suggestion fetches independently, so a
    /// response for a model the user has since cycled away from can't
    /// clobber a newer one — mirrors NewSessionSheetModel's request-ID guard.
    private var modelRequestIDs: [Int]
    private var effortRequestIDs: [Int]
    private var suggestionRequestSequence = 0
    private var availabilityRequestID = 0
    private var availabilityRequestStarted = false
    private var availabilityToggleRequestSequence = 0
    private var isShowing = false
    private var focusedAvailabilityToggleAgent: String?

    init(presentation: SettingsSheetPresentation, dismiss: @escaping () -> Void) {
        mutationClient = presentation.mutationClient
        modelClient = presentation.modelClient
        effortClient = presentation.effortClient
        self.dismiss = dismiss
        reviewerCommand = PullRequestReviewerPreference.command(in: .standard)
        spriteSizes = Dictionary(uniqueKeysWithValues: TrackerSpriteSetting.allCases.map { ($0, $0.size(in: .standard)) })
        let rowCount = RoleDefaultsSettingsModel.defaultAgents.count * RoleDefaultsSettingsModel.roles.count
        modelRequestIDs = Array(repeating: 0, count: rowCount)
        effortRequestIDs = Array(repeating: 0, count: rowCount)
        let instructionsStore = presentation.instructionsEditors ?? InstructionsEditorStore(runtime: presentation.runtime, client: presentation.mutationClient)
        self.instructionsStore = instructionsStore
        projects = SettingsProjectsModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient, instructionsStore: instructionsStore)
        projectSettings = ProjectSettingsModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient, instructionsStore: instructionsStore)
        instructionsPage = InstructionsPageModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient, store: instructionsStore)
        health = SessionHealthSettingsModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient)
        tmux = TmuxSettingsPageModel(mutationClient: presentation.mutationClient, openEditor: presentation.openTmuxConfig)
        childChanges = [
            projects.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            projectSettings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            instructionsPage.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            instructionsPage.actions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            health.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            instructionsStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
        ]
        projects.onOpenProject = { [weak self] projectID in
            self?.selectSection(.project(projectID))
        }
        projectSettings.instructions.onEditorOpened = { [weak self] in
            self?.close()
        }
        instructionsPage.actions.onEditorOpened = { [weak self] in
            self?.close()
        }
        projectSettings.onDeleted = { [weak self] in
            self?.selectSection(.projects)
        }
        if let landing = presentation.landing {
            land(on: landing)
        }
    }

    /// Opens the page of an instructions slot, the keys on its field.
    private func land(on slot: InstructionsSlot) {
        switch slot.scope {
        case .general:
            selectSection(.instructions)
            instructionsPage.focusField(of: slot.audience)
        case .project(let id):
            selectSection(.project(id))
            projectSettings.focusByClick(.instructions(InstructionsStop(audience: slot.audience)))
        }
    }

    /// A page's failed save, whichever page it came from, shows in the sheet's error row.
    var visibleError: String? {
        errorMessage ?? projects.errorMessage ?? projectSettings.errorMessage ?? projectSettings.instructions.errorMessage
            ?? instructionsPage.actions.errorMessage ?? health.errorMessage
    }

    var isAvailabilityLoaded: Bool { availability != nil }

    /// The sidebar tab's count at its right end: how many projects Projects lists.
    func sidebarBadge(for page: SettingsSection) -> String? {
        guard page == .projects, !projects.projectRows.isEmpty else {
            return nil
        }
        return "\(projects.projectRows.count)"
    }

    /// The sidebar tab's gold dot: Instructions while a general slot has unsaved text, Projects while a project's does.
    func sidebarMark(for page: SettingsSection) -> Bool {
        switch page {
        case .instructions:
            return InstructionsDrafts.generalIsDirty(instructionsStore.states)
        case .projects, .project:
            return InstructionsDrafts.projectsAreDirty(instructionsStore.states)
        case .agents, .display, .tmux:
            return false
        }
    }

    /// The piece of the Agents page the keys are on, for the page to scroll to.
    var agentsScrollID: AnyHashable {
        if let healthStop {
            return healthStop
        }
        return focusedAvailabilityToggleAgent == nil ? AgentsScrollTarget.defaults : AgentsScrollTarget.switch
    }

    func isAgentEnabled(_ agent: String) -> Bool {
        availability?.agents.first(where: { $0.name == agent })?.enabled ?? false
    }

    func isSavingAvailability(for agent: String) -> Bool {
        availabilityToggleRequestIDs[agent] != nil
    }

    func isAvailabilityUnverified(for agent: String) -> Bool {
        availabilityUnverifiedAgents.contains(agent)
    }

    func canUseAvailability(for agent: String) -> Bool {
        isAgentEnabled(agent) && !isAvailabilityUnverified(for: agent)
    }

    func availabilityStatusMessage(for agent: String) -> String {
        if isSavingAvailability(for: agent) {
            return isAvailabilityUnverified(for: agent)
                ? "Checking whether this change was saved…"
                : "Saving this preference…"
        }
        if isAvailabilityUnverified(for: agent) {
            return "Status unverified. Close and reopen Settings to reload."
        }
        return "Shown in New Session and allowed to launch. Running sessions stay available."
    }

    func availabilityAccessibilityValue(for agent: String) -> String {
        if isSavingAvailability(for: agent) {
            return isAvailabilityUnverified(for: agent) ? "Checking" : "Saving"
        }
        if isAvailabilityUnverified(for: agent) {
            return "Unverified"
        }
        return isAgentEnabled(agent) ? "Enabled" : "Disabled"
    }

    func isAvailabilityToggleFocused(for agent: String) -> Bool {
        focusedAvailabilityToggleAgent == agent
    }

    /// A disabled agent's saved value: a model by name with its id, an effort by its level. Nil when none is saved.
    func savedDefault(agent: String, role: String, field: RoleDefaultField) -> SessionModelOption? {
        guard let value = availability?.agents.first(where: { $0.name == agent })?.defaults[role] else {
            return nil
        }
        switch field {
        case .model:
            return value.model.isEmpty ? nil : SessionModelOption(modelID: value.model)
        case .effort:
            return value.reasoningEffort.isEmpty ? nil : SessionModelOption(id: value.reasoningEffort, label: value.reasoningEffort)
        }
    }

    /// Saves one agent's launch preference. Disabling takes effect in the view
    /// immediately; an ambiguous reply is reconciled before the preference is trusted.
    func setAgentEnabled(_ agent: String, enabled: Bool) {
        guard isAvailabilityLoaded,
              !isSavingAvailability(for: agent),
              !isAvailabilityUnverified(for: agent),
              isAgentEnabled(agent) != enabled else {
            return
        }

        let previousEnabled = isAgentEnabled(agent)
        let request: ServeMutationRequest
        do {
            request = try ServeMutationRequests.setAgentEnabled(agent: agent, enabled: enabled)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        errorMessage = nil
        availabilityToggleRequestSequence += 1
        let requestID = availabilityToggleRequestSequence
        availabilityToggleRequestIDs[agent] = requestID
        focusedAvailabilityToggleAgent = agent
        if !enabled {
            updateAgentEnabled(agent, enabled: false)
            state.invalidateOptions(agent: agent)
            invalidateSuggestions(for: agent)
            sinkNonce += 1
        }

        mutationClient.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.isShowing,
                      self.availabilityToggleRequestIDs[agent] == requestID else { return }
                switch result {
                case .success(let ack):
                    do {
                        let persisted = try ack.decoded(AgentAvailabilitySetAck.self)
                        guard persisted.agent == agent, persisted.enabled == enabled else {
                            throw ServeClientError.protocolError("agent availability response did not match the request")
                        }
                        self.updateAgentEnabled(agent, enabled: enabled)
                        self.finishAvailabilityToggle(agent, requestID: requestID, verified: true)
                        if enabled {
                            self.requestSuggestions(for: agent)
                        }
                    } catch {
                        self.reconcileAvailabilityToggle(agent, requestedEnabled: enabled, requestID: requestID)
                    }
                case .failure(let error):
                    if (error as? ServeClientError)?.isDefiniteServerRejection == true {
                        self.restoreRejectedAvailabilityToggle(
                            agent,
                            requestID: requestID,
                            previousEnabled: previousEnabled,
                            error: error
                        )
                    } else {
                        self.reconcileAvailabilityToggle(agent, requestedEnabled: enabled, requestID: requestID)
                    }
                }
            }
        }
    }

    /// Keeps every built-in harness present in the tab row while using the
    /// daemon's order for the entries it returned.
    func applyAvailability(_ response: AgentAvailability) {
        var entries = response.agents
        let names = Set(entries.map(\.name))
        for agent in RoleDefaultsSettingsModel.defaultAgents where !names.contains(agent) {
            entries.append(AgentAvailability.Entry(name: agent, enabled: true))
        }
        let orderedNames = entries.map(\.name)
        if state.agents != orderedNames {
            state.reconcileAgents(orderedNames)
            modelRequestIDs = Array(repeating: 0, count: state.rows.count)
            effortRequestIDs = Array(repeating: 0, count: state.rows.count)
        }
        availability = AgentAvailability(agents: entries)
        availabilityUnverifiedAgents.removeAll()
        availabilityToggleRequestIDs.removeAll()
        focusedAvailabilityToggleAgent = canUseAvailability(for: state.selectedAgent) ? nil : state.selectedAgent
    }

    private func readAvailability(completion: @escaping (Result<AgentAvailability, Error>) -> Void) {
        mutationClient.send(ServeMutationRequests.agentAvailability()) { result in
            let decoded = result.flatMap { ack in Result { try ack.decoded(AgentAvailability.self) } }
            DispatchQueue.main.async {
                completion(decoded)
            }
        }
    }

    private func reconcileAvailabilityToggle(_ agent: String, requestedEnabled: Bool, requestID: Int) {
        availabilityUnverifiedAgents.insert(agent)
        readAvailability { [weak self] result in
            guard let self,
                  self.isShowing,
                  self.availabilityToggleRequestIDs[agent] == requestID else { return }
            guard case .success(let response) = result,
                  let enabled = response.agents.first(where: { $0.name == agent })?.enabled else {
                self.finishAvailabilityToggle(agent, requestID: requestID, verified: false)
                return
            }
            self.updateAgentEnabled(agent, enabled: enabled)
            self.finishAvailabilityToggle(agent, requestID: requestID, verified: true)
            if enabled {
                self.requestSuggestions(for: agent)
            }
            if enabled != requestedEnabled {
                let agentName = AgentKind.displayName(for: agent)
                let status = enabled ? "enabled" : "disabled"
                self.errorMessage = "The saved \(agentName) setting is \(status). Try the switch again."
            }
        }
    }

    private func restoreRejectedAvailabilityToggle(
        _ agent: String,
        requestID: Int,
        previousEnabled: Bool,
        error: Error
    ) {
        updateAgentEnabled(agent, enabled: previousEnabled)
        finishAvailabilityToggle(agent, requestID: requestID, verified: true)
        if previousEnabled {
            requestSuggestions(for: agent)
        }
        errorMessage = error.localizedDescription
    }

    private func finishAvailabilityToggle(_ agent: String, requestID: Int, verified: Bool) {
        guard availabilityToggleRequestIDs[agent] == requestID else { return }
        if verified {
            availabilityUnverifiedAgents.remove(agent)
        }
        availabilityToggleRequestIDs.removeValue(forKey: agent)
    }

    private func updateAgentEnabled(_ agent: String, enabled: Bool) {
        guard let availability,
              let updated = availability.updatingEnabled(enabled, for: agent) else {
            return
        }
        self.availability = updated
    }

    private func updateSavedDefault(agent: String, role: String, model: String, reasoningEffort: String) {
        guard let availability,
              let index = availability.agents.firstIndex(where: { $0.name == agent }) else {
            return
        }
        var entries = availability.agents
        let current = entries[index]
        var defaults = current.defaults
        defaults[role] = AgentAvailability.RoleDefault(model: model, reasoningEffort: reasoningEffort)
        entries[index] = AgentAvailability.Entry(name: agent, enabled: current.enabled, defaults: defaults)
        self.availability = AgentAvailability(agents: entries)
    }

    private func requestSuggestionsForEnabledAgents() {
        for index in state.rows.indices where isAgentEnabled(state.rows[index].agent) {
            requestModelSuggestions(rowIndex: index)
            requestEffortSuggestions(rowIndex: index)
        }
    }

    private func requestSuggestions(for agent: String) {
        guard canUseAvailability(for: agent) else { return }
        for index in state.rows.indices where state.rows[index].agent == agent {
            requestModelSuggestions(rowIndex: index)
            requestEffortSuggestions(rowIndex: index)
        }
    }

    private func invalidateSuggestions(for agent: String) {
        for index in state.rows.indices where state.rows[index].agent == agent {
            modelRequestIDs[index] = nextSuggestionRequestID()
            effortRequestIDs[index] = nextSuggestionRequestID()
        }
    }

    private func nextSuggestionRequestID() -> Int {
        suggestionRequestSequence += 1
        return suggestionRequestSequence
    }

    func selectSection(_ next: SettingsSection) {
        let previous = section
        if case .project = previous, next != previous {
            projectSettings.leave()
        }
        state.endPickerSearch()
        reviewerEditing = false
        sinkNonce += 1
        section = next
        showFirstStop(of: next)
        if case .project(let projectID) = next, next != previous {
            projectSettings.show(projectID: projectID)
        }
        if next == .tmux { tmux.loadIfNeeded() }
    }

    /// Every page opens on its first stop, highlighted: Agents on its hand-off limit; Projects, Instructions and Tmux on their first
    /// row or action; Display on its attached sprite size. A project's page sets its own.
    private func showFirstStop(of page: SettingsSection) {
        switch page {
        case .agents:
            state.focusedRoleIndex = 0
            state.focusedField = .model
            healthStop = .limit
            focusedAvailabilityToggleAgent = nil
        case .projects:
            projects.showFirstRow()
        case .instructions:
            instructionsPage.showFirstStop()
        case .tmux:
            tmux.showFirstAction()
        case .display:
            displayStop = .sprite(.attached)
        case .project:
            break
        }
    }

    func setReviewerCommand(_ command: String) {
        reviewerCommand = command
        PullRequestReviewerPreference.save(command, in: .standard)
    }

    func spriteSize(for setting: TrackerSpriteSetting) -> TrackerSpriteSize {
        spriteSizes[setting] ?? .standard
    }

    func setSpriteSize(_ size: TrackerSpriteSize, for setting: TrackerSpriteSetting) {
        displayStop = .sprite(setting)
        guard spriteSize(for: setting) != size else { return }
        spriteSizes[setting] = size
        setting.save(size, in: .standard)
    }

    /// The reviewer command field gained or lost the keyboard: a click into it starts typing, and leaving it stops.
    func setReviewerEditing(_ editing: Bool) {
        guard section == .display else { return }
        displayStop = .reviewer
        reviewerEditing = editing
    }

    /// Return on the command field: the field takes the typing.
    private func beginReviewerEditing() {
        displayStop = .reviewer
        reviewerEditing = true
        reviewerFocusNonce += 1
    }

    /// Return or Esc ends the command's typing. The focus sink takes the caret back, and the field stays highlighted.
    private func endReviewerEditing() {
        reviewerEditing = false
        sinkNonce += 1
    }

    /// K and J step up and down through the sidebar's entries, wrapping as the agent tabs do. Arranging holds the section:
    /// K and J move a row there, and Save or Esc ends it first.
    private func moveSection(_ delta: Int) {
        guard !projects.isArranging else {
            return
        }
        selectSection(SettingsSidebar.step(from: section, by: delta))
    }

    func present() {
        isShowing = true
        if section == .tmux { tmux.loadIfNeeded() }
        guard !availabilityRequestStarted else {
            return
        }
        availabilityRequestStarted = true
        availabilityRequestID += 1
        let requestID = availabilityRequestID
        readAvailability { [weak self] result in
            guard let self, self.isShowing, self.availabilityRequestID == requestID else { return }
            switch result {
            case .success(let response):
                self.applyAvailability(response)
                self.errorMessage = nil
                self.requestSuggestionsForEnabledAgents()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Invalidates any in-flight suggestion fetches so a response arriving
    /// after the sheet closes cannot mutate state nobody will ever see.
    func disappear() {
        isShowing = false
        availabilityRequestStarted = false
        availabilityRequestID += 1
        availabilityUnverifiedAgents.formUnion(availabilityToggleRequestIDs.keys)
        availabilityToggleRequestIDs.removeAll()
        for index in modelRequestIDs.indices {
            modelRequestIDs[index] = nextSuggestionRequestID()
        }
        for index in effortRequestIDs.indices {
            effortRequestIDs[index] = nextSuggestionRequestID()
        }
    }

    func focus(role: String, field: RoleDefaultField) {
        guard let roleIndex = RoleDefaultsSettingsModel.roles.firstIndex(of: role) else {
            return
        }
        focusedAvailabilityToggleAgent = nil
        healthStop = nil
        state.focusedRoleIndex = roleIndex
        state.focusedField = field
    }

    func selectTab(_ index: Int) {
        state.selectTab(index)
        refocusAfterTabChange()
        sinkNonce += 1
    }

    /// A new tab keeps the Session health stop when it has the keys, as those stops are the same on every tab. Otherwise a
    /// disabled agent puts the focus on its switch, and an enabled one on the field it had.
    private func refocusAfterTabChange() {
        focusedAvailabilityToggleAgent = healthStop != nil || canUseAvailability(for: state.selectedAgent) ? nil : state.selectedAgent
    }

    private func moveTab(_ delta: Int) {
        state.moveTab(delta)
        refocusAfterTabChange()
        sinkNonce += 1
    }

    func focusNonce(role: String, field: RoleDefaultField) -> Int {
        focusNonces[role]?[field] ?? 0
    }

    func search(role: String, field: RoleDefaultField) {
        guard canUseAvailability(for: state.selectedAgent) else { return }
        focus(role: role, field: field)
        if state.pickerMode == .select { applyPickerCommand(.startSearch(.editCurrent)) }
    }

    func typePickerText(_ text: String, role: String, field: RoleDefaultField) {
        guard canUseAvailability(for: state.selectedAgent) else { return }
        search(role: role, field: field)
        state.typePickerText(text)
    }

    func pickSuggestion(visibleRow: Int) {
        guard canUseAvailability(for: state.selectedAgent) else { return }
        changeFocusedValue { self.state.pickSuggestion(visibleRow: visibleRow) }
    }

    private func applyPickerCommand(_ command: PickerFieldCommand) {
        changeFocusedValue { self.state.applyPickerCommand(command) }
    }

    /// The Settings keys (`SettingsKeys`). A focused search takes its own keys first: a model or reasoning search's, or a
    /// colour's. Then the page's route decides, and its command runs on the focused stop. A key the focused text takes passes
    /// to it.
    func handle(_ event: NSEvent) -> Bool {
        let press = event.keymapPress
        if handleSearchKey(press) {
            return true
        }
        switch SettingsKeys.route(press, in: keyState) {
        case .typed, .passThrough:
            return false
        case .consumed:
            return true
        case .command(let command):
            perform(command)
            return true
        }
    }

    /// What the key route reads for a press: the page, whether its focused stop takes typed text, and whether Projects is
    /// arranging.
    private var keyState: SettingsKeyState {
        SettingsKeyState(page: section, editing: isEditingFocusedStop, arranging: projects.isArranging, multiline: isTypingInstructions)
    }

    /// Whether the typing is in an instructions text field, where Return is a line break.
    private var isTypingInstructions: Bool {
        switch section {
        case .instructions:
            return instructionsPage.actions.typing != nil
        case .project:
            return projectSettings.instructions.typing != nil
        default:
            return false
        }
    }

    /// Whether the focused stop takes typed text now: a model or reasoning search, a project's name being typed in or its
    /// colour search, or the Display page's command being typed in.
    private var isEditingFocusedStop: Bool {
        switch section {
        case .agents:
            return state.pickerMode == .search
        case .project:
            return projectSettings.isEditing
        case .display:
            return reviewerEditing
        case .instructions:
            return instructionsPage.actions.typing != nil
        case .projects, .tmux:
            return false
        }
    }

    /// Runs a page's command on its focused stop.
    private func perform(_ command: SettingsKeyCommand) {
        switch command {
        case .activate:
            activateFocusedStop()
        case .save:
            saveFocusedInstructions()
        case .back:
            backOneLevel()
        case .moveStop(let delta):
            leaveEditing()
            moveStop(delta)
        case .changeValue(let delta):
            leaveEditing()
            changeValue(delta)
        case .page(let delta):
            moveSection(delta)
        case .agentTab(let delta):
            moveTab(delta)
        case .arrange:
            projects.beginArrange()
        case .add:
            projects.addProject()
        case .moveArrangedRow(let delta):
            projects.moveArrangedRow(at: projects.highlightIndex, by: delta)
        }
    }

    /// ⌘S: saves the instructions field the keys are on. Other pages have nothing to save.
    private func saveFocusedInstructions() {
        switch section {
        case .instructions:
            instructionsPage.saveFocused()
        case .project:
            projectSettings.saveInstructions()
        default:
            break
        }
    }

    /// Return on the focused stop: it opens, toggles, runs, or enters its field or search. Return on a field or search that
    /// already takes the typing ends it, as Esc does.
    private func activateFocusedStop() {
        if isEditingFocusedStop {
            leaveEditing()
            return
        }
        switch section {
        case .agents:
            if healthStop != nil {
                // A value stop: h and l change it, and Return has nothing to open.
                return
            }
            if isAvailabilityToggleFocused(for: state.selectedAgent) {
                setAgentEnabled(state.selectedAgent, enabled: !isAgentEnabled(state.selectedAgent))
            } else {
                search(role: RoleDefaultsSettingsModel.roles[state.focusedRoleIndex], field: state.focusedField)
            }
        case .projects:
            projects.submit()
        case .project:
            projectSettings.activate()
        case .instructions:
            instructionsPage.activate()
        case .display:
            if displayStop == .reviewer {
                beginReviewerEditing()
            }
        case .tmux:
            tmux.performFocused()
        }
    }

    /// Esc: leaves the focused field or search, cancels arranging, goes from a project's page back to Projects with that
    /// project's row highlighted, or closes the sheet from a top-level page.
    private func backOneLevel() {
        if isEditingFocusedStop {
            leaveEditing()
        } else if section == .projects, projects.isArranging {
            projects.cancelArrange()
        } else if section.parentPage != nil {
            leaveProjectPage()
        } else {
            close()
        }
    }

    /// Goes from a project's page back to Projects, with that project's row highlighted while the list still shows it. The
    /// breadcrumb's arrow and "Projects" call it as Esc does, and a name being typed is saved on the way.
    func leaveProjectPage() {
        guard let parent = section.parentPage else {
            return
        }
        let leaving = section
        selectSection(parent)
        if case .project(let projectID) = leaving {
            projects.highlightProject(projectID)
        }
    }

    /// Leaves the focused field or search: a model or reasoning search ends, a name being typed is saved, a colour search
    /// ends, and the reviewer command stops taking the typing.
    private func leaveEditing() {
        guard isEditingFocusedStop else {
            return
        }
        switch section {
        case .agents:
            applyPickerCommand(.endSearch)
        case .project:
            projectSettings.leaveEditing()
            sinkNonce += 1
        case .display:
            endReviewerEditing()
        case .instructions:
            instructionsPage.actions.endTyping()
            sinkNonce += 1
        case .projects, .tmux:
            break
        }
    }

    /// j and k (and ⇧⌘J, ⇧⌘K): the next or previous stop on the page.
    private func moveStop(_ delta: Int) {
        switch section {
        case .agents:
            moveModelsFocus(delta)
        case .projects:
            projects.moveHighlight(by: delta)
        case .project:
            sinkNonce += 1
            projectSettings.moveStop(by: delta)
        case .instructions:
            instructionsPage.moveStop(by: delta)
        case .tmux:
            tmux.moveFocus(delta)
        case .display:
            moveDisplayStop(delta)
        }
    }

    /// h and l (and ⇧⌘H, ⇧⌘L): the focused stop's value. A stop with no value takes the key and does nothing.
    private func changeValue(_ delta: Int) {
        switch section {
        case .agents:
            if let stop = healthStop {
                health.step(stop, delta)
            } else {
                cycleFocusedValue(delta)
            }
        case .display:
            if case .sprite(let setting) = displayStop {
                setSpriteSize(spriteSize(for: setting).stepped(by: delta), for: setting)
            }
        case .project:
            projectSettings.cycleColor(delta)
            projectSettings.shiftInstructionsPart(delta)
        case .instructions:
            instructionsPage.changeValue(by: delta)
        case .projects, .tmux:
            break
        }
    }

    /// A stop on the Models page.
    private enum ModelsStop: Equatable {
        case field(Int)
        case health(HealthStop)
        case agentSwitch
    }

    /// The Agents stops in the order j walks them, which is the order the page draws them, wrapping: the hand-off limit and the
    /// budget, the agent switch, then the master's model and reasoning and the worker's. A disabled agent has no fields, so only
    /// the two health stops and the switch.
    private func moveModelsFocus(_ delta: Int) {
        state.endPickerSearch()
        let agent = state.selectedAgent
        let fields = canUseAvailability(for: agent) ? (0..<RoleDefaultsSettingsModel.focusableFieldCount).map(ModelsStop.field) : []
        let stops: [ModelsStop] = [.health(.limit), .health(.budget), .agentSwitch] + fields
        let current: ModelsStop
        if let stop = healthStop {
            current = .health(stop)
        } else if focusedAvailabilityToggleAgent == agent {
            current = .agentSwitch
        } else {
            current = .field(state.focusedRoleIndex * 2 + (state.focusedField == .model ? 0 : 1))
        }
        let target: ModelsStop
        if let index = stops.firstIndex(of: current) {
            target = stops[((index + delta) % stops.count + stops.count) % stops.count]
        } else {
            // The focus sits on a field the disabled agent no longer has.
            target = delta > 0 ? stops[0] : stops[stops.count - 1]
        }
        if case .health(let stop) = target {
            healthStop = stop
        } else {
            healthStop = nil
        }
        focusedAvailabilityToggleAgent = target == .agentSwitch ? agent : nil
        if case .field(let index) = target {
            state.focusedRoleIndex = index / 2
            state.focusedField = index.isMultiple(of: 2) ? .model : .effort
        }
        sinkNonce += 1
    }

    /// A Session health stop's click: the stop is focused, any model search ends, and its value steps.
    func stepHealth(_ stop: HealthStop, _ delta: Int) {
        state.endPickerSearch()
        focusedAvailabilityToggleAgent = nil
        healthStop = stop
        sinkNonce += 1
        health.step(stop, delta)
    }

    /// The Display page's stops in order, wrapping: the two sprite sizes, then the reviewer command. j and k move between them.
    private func moveDisplayStop(_ delta: Int) {
        let stops = DisplayStop.all
        let index = stops.firstIndex(of: displayStop) ?? 0
        displayStop = stops[((index + delta) % stops.count + stops.count) % stops.count]
    }

    /// A model or reasoning search takes its own keys (`SettingsKeys.searchCommand`): the arrows move its suggestions, Return
    /// picks, and Esc restores. Normal mode takes none of them, so a typed letter never starts a search.
    private func handlePickerKey(_ press: Keymap.KeyPress) -> Bool {
        guard state.pickerMode == .search,
              canUseAvailability(for: state.selectedAgent),
              !isAvailabilityToggleFocused(for: state.selectedAgent) else {
            return false
        }
        guard let command = SettingsKeys.searchCommand(press, mode: state.pickerMode, showsSuggestions: state.showsPickerSuggestions) else {
            return false
        }
        applyPickerCommand(command)
        return true
    }

    /// A focused search takes its keys before the page's route: a model or reasoning search's, or a colour's.
    private func handleSearchKey(_ press: Keymap.KeyPress) -> Bool {
        switch section {
        case .agents:
            return handlePickerKey(press)
        case .project:
            return projectSettings.handleColorKey(press)
        case .projects, .instructions, .display, .tmux:
            return false
        }
    }

    /// Closes the sheet. Every change already applies the moment it's made,
    /// so there's no separate commit/discard step left — closing never waits
    /// on an in-flight save. A save that fails after the sheet is gone has
    /// nowhere left to show its error; that's an accepted tradeoff of
    /// applying live instead of batching behind a confirm step.
    func close() {
        // A name still being typed is saved first.
        projectSettings.leave()
        disappear()
        dismiss()
    }

    /// Cycles whichever field currently has focus and, if that actually
    /// changed the row's value, sends it immediately. Changing the model
    /// invalidates the effort list (valid levels can depend on the model), so
    /// only that case re-fetches; cycling the effort itself needs no refetch.
    private func cycleFocusedValue(_ delta: Int) {
        guard !isAvailabilityToggleFocused(for: state.selectedAgent) else { return }
        changeFocusedValue { self.state.cycleFocusedValue(delta) }
    }

    /// Query edits never persist. A pick or cycle saves only an actual selection change.
    private func changeFocusedValue(_ change: () -> Void) {
        guard canUseAvailability(for: state.selectedAgent), !isAvailabilityToggleFocused(for: state.selectedAgent) else {
            return
        }
        guard let rowIndex = state.focusedRowIndex else {
            return
        }
        let field = state.focusedField
        let previousRow = state.rows[rowIndex]
        let previousMode = state.pickerMode
        change()
        switch PickerFieldMode.caretChange(from: previousMode, to: state.pickerMode, fieldFocused: true) {
        case .intoText: focusNonces[previousRow.role, default: [:]][field, default: 0] += 1
        case .outOfText: sinkNonce += 1
        case nil: break
        }
        let row = state.rows[rowIndex]
        // Guards against sending both fields empty (which the backend
        // rejects) when a cycle press lands before this row's options have
        // resolved and produces no real change.
        guard row.selectedModel != previousRow.selectedModel || row.selectedReasoningEffort != previousRow.selectedReasoningEffort else {
            return
        }
        if row.selectedModel != previousRow.selectedModel {
            requestEffortSuggestions(rowIndex: rowIndex)
        }
        errorMessage = nil
        sendRoleDefault(agent: row.agent, role: row.role, model: row.selectedModel, reasoningEffort: row.selectedReasoningEffort)
    }

    private func requestModelSuggestions(rowIndex: Int) {
        guard let modelClient,
              state.rows.indices.contains(rowIndex),
              canUseAvailability(for: state.rows[rowIndex].agent) else {
            return
        }
        let requestID = nextSuggestionRequestID()
        modelRequestIDs[rowIndex] = requestID
        let row = state.rows[rowIndex]
        modelClient.suggestModels(agent: row.agent, role: row.role, refresh: false) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.modelRequestIDs.indices.contains(rowIndex),
                      self.modelRequestIDs[rowIndex] == requestID,
                      self.canUseAvailability(for: row.agent) else {
                    return
                }
                if case .success(let response) = result {
                    self.state.setModelOptions(
                        response.models,
                        defaultModel: response.defaultModel,
                        agent: row.agent,
                        role: row.role
                    )
                }
            }
        }
    }

    private func requestEffortSuggestions(rowIndex: Int) {
        guard let effortClient,
              state.rows.indices.contains(rowIndex),
              canUseAvailability(for: state.rows[rowIndex].agent) else {
            return
        }
        let requestID = nextSuggestionRequestID()
        effortRequestIDs[rowIndex] = requestID
        let row = state.rows[rowIndex]
        let model = row.selectedModel
        effortClient.suggestReasoningEfforts(agent: row.agent, role: row.role, model: model) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.effortRequestIDs.indices.contains(rowIndex),
                      self.effortRequestIDs[rowIndex] == requestID,
                      self.canUseAvailability(for: row.agent) else {
                    return
                }
                if case .success(let response) = result {
                    self.state.setEffortOptions(
                        response.efforts,
                        defaultLevel: response.defaultEffort,
                        agent: row.agent,
                        role: row.role
                    )
                }
            }
        }
    }

    private func sendRoleDefault(agent: String, role: String, model: String, reasoningEffort: String) {
        guard canUseAvailability(for: agent) else {
            return
        }
        do {
            let request = try ServeMutationRequests.setRoleDefault(agent: agent, role: role, model: model, reasoningEffort: reasoningEffort)
            mutationClient.send(request) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    switch result {
                    case .success(let ack):
                        let persisted = ack.data as? [String: Any]
                        let savedModel = persisted?["model"] as? String ?? model
                        let savedEffort = persisted?["reasoning_effort"] as? String ?? reasoningEffort
                        self.updateSavedDefault(agent: agent, role: role, model: savedModel, reasoningEffort: savedEffort)
                        self.state.markSaved(
                            agent: agent,
                            role: role,
                            model: savedModel,
                            reasoningEffort: savedEffort,
                            sentModel: model,
                            sentReasoningEffort: reasoningEffort
                        )
                    case .failure(let error):
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
