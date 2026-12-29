import AppKit
import Combine
import QuestmasterCore

private struct AgentAvailabilitySetAck: Decodable {
    let agent: String
    let enabled: Bool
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
    let daemon: DaemonSettingsPageModel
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
        daemon = DaemonSettingsPageModel(mutationClient: presentation.mutationClient)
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
        case .agents, .display, .tmux, .daemon:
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
        if next == .daemon { daemon.refresh() }
    }

    /// Every page opens on its first stop, highlighted: Agents on its hand-off limit; Projects, Instructions and Tmux on their first
    /// row or action; Display on its attached sprite size. A project's page sets its own, and
    /// Daemon only shows, so it has no stop.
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
        case .project, .daemon:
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
        if section == .daemon { daemon.refresh() }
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
        case .projects, .tmux, .daemon:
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
        case .daemon:
            break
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
        case .projects, .tmux, .daemon:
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
        case .daemon:
            break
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
        case .projects, .tmux, .daemon:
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
        case .projects, .instructions, .display, .tmux, .daemon:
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
