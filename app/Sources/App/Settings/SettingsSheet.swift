import AppKit
import Combine
import QuestmasterCore
import SwiftUI

@MainActor
final class SettingsSheetPresenter: ObservableObject {
    @Published var presentation: SettingsSheetPresentation?

    func present(
        mutationClient: ServeMutationSending,
        modelClient: ServeModelSuggesting?,
        effortClient: ServeReasoningEffortSuggesting?,
        runtime: RuntimeStore,
        openTmuxConfig: @escaping TmuxSettingsPageModel.EditorOpening = { _, completion in completion(.failure(ArtifactExternalOpenError.missingSession)) }
    ) {
        presentation = SettingsSheetPresentation(
            mutationClient: mutationClient,
            modelClient: modelClient,
            effortClient: effortClient,
            runtime: runtime,
            openTmuxConfig: openTmuxConfig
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
    var openTmuxConfig: TmuxSettingsPageModel.EditorOpening = { _, completion in completion(.failure(ArtifactExternalOpenError.missingSession)) }
}

/// settings-models.svg, widened to the sheet's 1200 x 940: the sections as pill tabs down the left (280 wide), and the
/// selected section on the right (860 wide): the agent tabs and availability switch, then a "Master" and a "Worker" section,
/// each a bold title over a vine-ended rule and separate searchable model and reasoning fields.
enum SettingsMetrics {
    static let inset = PanelMetrics.contentInset
    static let sidebarWidth: CGFloat = 280
    static let columnSpacing = Space.section
    static let columnWidth = SettingsSheetModel.sheetSize.width - 2 * inset - sidebarWidth - columnSpacing
    static let sidebarSpacing = Space.item
    /// A section's glyph fills its tab's 20pt icon square. The keylined brain, folder and terminal measure 15 x 15, 15 x 14
    /// and 15 x 13 there, against the SF symbols' 15.6 x 15, 16.3 x 13.2 and 16.0 x 12.5 that the tab fitted into that square.
    static let sectionIconSide: CGFloat = PillTabMetrics.iconSide
    /// The availability row follows the agent tabs by one section gap.
    static let availabilityOffset = PillTabMetrics.rowHeight + Space.section
    static let availabilityHeight = ControlHeight.field + Space.row
    /// The first role section follows the availability row by one group gap.
    static let firstSectionBaseline = availabilityOffset + availabilityHeight + Space.group
    /// Each role section title sits 175 below the previous one.
    static let sectionPitch: CGFloat = 175
    /// From a section title's baseline: its rule, then each row's picker top, 55 apart (a field and the 20 between).
    static let ruleDrop: CGFloat = 15
    static let firstRowDrop: CGFloat = 35
    static let rowPitch = pickerHeight + Space.section
    static let labelWidth: CGFloat = 150
    static let labelBaseline = FormFieldMetrics.baseline
    static let pickerHeight = ControlHeight.field
    /// The ghost of the picker's value, and the opacities the whole ghost breathes between.
    static let skeletonValueWidth: CGFloat = 40
    static let skeletonPulseFrom = 0.5
    static let skeletonPulseTo = 0.7
}

extension SettingsSection {
    /// The sidebar's label. Only the sidebar's own entries are labelled: a project's page sits under Projects.
    var title: String {
        switch self {
        case .modelsAndReasoning:
            return "Models and Reasoning"
        case .projects, .project:
            return "Projects"
        case .memory:
            return "Memory"
        case .tmux:
            return "Tmux"
        case .watcher:
            return "Watcher"
        case .tracker:
            return "Tracker"
        }
    }

    var icon: AppIcon {
        switch self {
        case .modelsAndReasoning:
            return .settingsModelsBrain
        case .projects, .project:
            return .settingsProjectsFolder
        case .memory:
            return .artifactMarkdownNotebook
        case .tmux:
            return .discShellTerminal
        case .watcher:
            return .watcherEye
        case .tracker:
            return .trackerBanner
        }
    }
}

struct SettingsSheetView: View {
    @StateObject private var model: SettingsSheetModel

    /// Role groups shown for the active tab, top-to-bottom.
    private static let roleGroups = [("master", "Master"), ("worker", "Worker")]

    init(presentation: SettingsSheetPresentation, dismiss: @escaping () -> Void) {
        _model = StateObject(wrappedValue: SettingsSheetModel(presentation: presentation, dismiss: dismiss))
    }

    /// For the render previews, which open the sheet already in a state (a section, arrange mode).
    init(model: SettingsSheetModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        ModalSheetScaffold(
            title: "Settings",
            errorMessage: model.visibleError
        ) {
            HStack(alignment: .top, spacing: SettingsMetrics.columnSpacing) {
                sidebar
                sectionColumn
            }
            .padding(.horizontal, SettingsMetrics.inset)
            // Greedy on height so this area absorbs the sheet's fixed 1200 x 940 footprint and the
            // content stays pinned to the top.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: SettingsSheetModel.sheetSize.width, height: SettingsSheetModel.sheetSize.height)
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

    /// The sidebar's pages in order. A project's page is open under Projects, which stays selected while it is.
    private var sidebar: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: SettingsMetrics.sidebarSpacing) {
                    ForEach(SettingsSidebar.pages, id: \.self) { page in
                        sidebarTab(page)
                            .id(page)
                    }
                }
                .frame(width: SettingsMetrics.sidebarWidth)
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
            accessibilityLabel: "Settings section \(title)"
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectSection(page) }
    }

    private var sectionColumn: some View {
        Group {
            switch model.section {
            case .modelsAndReasoning:
                modelsColumn
            case .projects:
                SettingsProjectsView(model: model.projects)
            case .project:
                ProjectSettingsView(model: model.projectSettings, onBack: { model.leaveProjectPage() })
            case .memory:
                MemoryPageView(model: model.memory)
            case .tmux:
                TmuxSettingsView(model: model.tmux)
            case .watcher:
                watcherColumn
            case .tracker:
                TrackerSettingsView(model: model)
            }
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
    }

    private var watcherColumn: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.item) {
                Text("Watcher")
                    .font(Font(AppFonts.settingsSectionTitle))
                    .foregroundStyle(AppPalette.text.swiftUI)
                SettingsSectionRule(width: SettingsMetrics.columnWidth)
            }
            VStack(alignment: .leading, spacing: Space.item) {
                Text("Reviewer command")
                    .font(Font(AppFonts.settingsLabel))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                FormTextField(
                    text: Binding(get: { model.reviewerCommand }, set: model.setReviewerCommand),
                    placeholder: PullRequestReviewerPreference.defaultCommand,
                    focusNonce: model.reviewerFocusNonce,
                    focused: model.reviewerFocused,
                    onFocusChanged: model.setReviewerEditing
                )
                .accessibilityLabel("Reviewer command")
                Text("The PR URL is passed as the final argument. Clear the field to use \(PullRequestReviewerPreference.defaultCommand).")
                    .font(Font(AppFonts.settingsDescription))
                    .foregroundStyle(AppPalette.settingsDescription.swiftUI)
            }
        }
        .padding(.top, Space.section)
    }

    private var modelsColumn: some View {
        ZStack(alignment: .topLeading) {
            PillTabRow(
                tabs: model.state.agents.map { .agent($0) },
                selectedID: model.state.selectedAgent,
                // The sheet's tab keys drive these tabs, so they always have keyboard focus.
                focused: true,
                onSelect: { agent in
                    if let index = model.state.agents.firstIndex(of: agent) {
                        model.selectTab(index)
                    }
                }
            )
            availabilityRow
            ForEach(Array(Self.roleGroups.enumerated()), id: \.offset) { offset, group in
                roleSection(role: group.0, title: group.1)
                    .offset(y: SettingsMetrics.firstSectionBaseline + CGFloat(offset) * SettingsMetrics.sectionPitch)
                    .zIndex(RoleDefaultsSettingsModel.roles[model.state.focusedRoleIndex] == group.0 ? 1 : 0)
            }
        }
    }

    private var availabilityRow: some View {
        let agent = model.state.selectedAgent
        let agentName = AgentKind.displayName(for: agent)
        return HStack(alignment: .center, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.row) {
                Text("Enable Agent")
                    .font(Font(AppFonts.settingsLabel))
                    .foregroundStyle(AppPalette.textBody.swiftUI)
                Text(model.availabilityStatusMessage(for: agent))
                    .font(Font(AppFonts.settingsDescription))
                    .foregroundStyle(AppPalette.settingsDescription.swiftUI)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Enable \(agentName)", isOn: Binding(
                get: { model.isAgentEnabled(agent) },
                set: { model.setAgentEnabled(agent, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(SettingsSwitchStyle())
            .overlay {
                if model.isAvailabilityToggleFocused(for: agent) {
                    Capsule()
                        .strokeBorder(OutlineLook.field(focused: true).border.color.swiftUI, lineWidth: Token.Size.divider)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Enable \(agentName)")
            .accessibilityValue(model.availabilityAccessibilityValue(for: agent))
            .accessibilityHint("Turning this off hides \(agentName) from New Session and blocks launches. Running sessions stay available.")
            .disabled(!model.isAvailabilityLoaded || model.isSavingAvailability(for: agent) || model.isAvailabilityUnverified(for: agent))
        }
        .frame(width: SettingsMetrics.columnWidth, height: SettingsMetrics.availabilityHeight, alignment: .center)
        .offset(y: SettingsMetrics.availabilityOffset)
    }

    /// Laid out from the title's baseline, which sits at the section's top.
    @ViewBuilder
    private func roleSection(role: String, title: String) -> some View {
        if let rowIndex = model.state.index(agent: model.state.selectedAgent, role: role) {
            let row = model.state.rows[rowIndex]
            let unavailable = !model.canUseAvailability(for: row.agent)
            ZStack(alignment: .topLeading) {
                BaselineText(title, font: AppFonts.settingsSectionTitle, color: AppPalette.text, baseline: 0)
                SettingsSectionRule(width: SettingsMetrics.columnWidth)
                    .offset(y: SettingsMetrics.ruleDrop)
                roleField(role: role, field: .model, title: "Model", isLoading: !row.hasResolvedModelOptions)
                .offset(y: SettingsMetrics.firstRowDrop)
                .zIndex(model.state.focusedField == .model ? 1 : 0)
                roleField(role: role, field: .effort, title: "Reasoning effort", isLoading: !row.hasResolvedEffortOptions)
                .offset(y: SettingsMetrics.firstRowDrop + SettingsMetrics.rowPitch)
            }
            .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
            .opacity(model.isAvailabilityLoaded && unavailable ? Token.Opacity.dimmed : 1)
        }
    }

    private func roleField(role: String, field: RoleDefaultField, title: String, isLoading: Bool) -> some View {
        let agent = model.state.selectedAgent
        let focused = !model.isAvailabilityToggleFocused(for: agent)
            && RoleDefaultsSettingsModel.roles[model.state.focusedRoleIndex] == role
            && model.state.focusedField == field
        let unavailable = !model.canUseAvailability(for: agent)
        let disabled = model.isAvailabilityLoaded && unavailable
        let waiting = !model.isAvailabilityLoaded || (!unavailable && isLoading)
        return SettingsRoleRow(title: title, isLoading: waiting) {
            if disabled {
                SettingsSavedDefaultControl(
                    value: model.savedDefault(agent: agent, role: role, field: field),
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
                    onFocusChanged: { editing in
                        if editing { model.search(role: role, field: field) }
                    }
                )
                .accessibilityLabel("\(role) \(title)")
                .suggestionDropdown(focused && model.state.showsPickerSuggestions ? SuggestionDropdown(
                    rows: model.state.pickerSuggestions.map(\.label),
                    highlightedIndex: model.state.pickerWindow.visibleHighlightIndex,
                    onSelect: { model.pickSuggestion(visibleRow: $0) }
                ) : nil)
            }
        }
    }
}

/// A saved value remains readable when its agent is disabled, while avoiding
/// a focusable field or suggestion list.
private struct SettingsSavedDefaultControl: View {
    let value: String
    let accessibilityLabel: String

    var body: some View {
        BaselineText(
            value.isEmpty ? "Not configured" : value,
            font: AppFonts.questLogBody,
            color: value.isEmpty ? AppPalette.textMeta : AppPalette.textBody,
            baseline: FormFieldMetrics.baseline
        )
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, FormFieldMetrics.textInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .fieldChrome(focused: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(value.isEmpty ? "Not configured" : value)
    }
}

private struct AgentAvailabilitySetAck: Decodable {
    let agent: String
    let enabled: Bool
}

/// The rule under a section title: a 1pt line with the Quest Log's rule vines at each end. `QuestLogArt`
/// draws them about its rule at y 206 from x 20; here they hang off a line at the frame's top.
struct SettingsSectionRule: View {
    let width: CGFloat

    private static let svgRuleY: CGFloat = 206
    private static let svgVineLeft: CGFloat = 20
    private static let svgVineRight: CGFloat = 453
    /// The vine art stands 8 above the line and 9 below it, inside a 20pt band; the line runs 4 in from each end, into
    /// the vines' path data.
    private static let svgReachAbove: CGFloat = 8
    private static let bandHeight: CGFloat = 20
    private static let svgLineInset: CGFloat = 4

    var body: some View {
        Canvas { context, _ in
            let color = GraphicsContext.Shading.color(AppPalette.line.swiftUI)
            let dy = Self.svgReachAbove - Self.svgRuleY
            let pieces = QuestLogArt.ruleVineLeft.map { (SVGPath.parse($0.d, dx: -Self.svgVineLeft, dy: dy), $0.evenOdd) }
                + QuestLogArt.ruleVineRight.map { (SVGPath.parse($0.d, dx: width - Self.svgVineRight, dy: dy), $0.evenOdd) }
            for (path, evenOdd) in pieces {
                context.fill(path, with: color, style: FillStyle(eoFill: evenOdd))
            }
            context.fill(Path(CGRect(x: Self.svgLineInset, y: Self.svgReachAbove, width: width - 2 * Self.svgLineInset, height: Token.Size.divider)), with: color)
        }
        .frame(width: width, height: Self.bandHeight)
        .offset(y: -Self.svgReachAbove)
    }
}

/// A label and the same searchable field used in New Session, with no description line.
private struct SettingsRoleRow<Input: View>: View {
    let title: String
    let isLoading: Bool
    @ViewBuilder var input: () -> Input

    var body: some View {
        HStack(alignment: .top, spacing: Space.item) {
            BaselineText(title, font: AppFonts.settingsLabel, color: AppPalette.text, baseline: SettingsMetrics.labelBaseline)
                .frame(width: SettingsMetrics.labelWidth, alignment: .leading)
            if isLoading {
                SettingsSkeletonControl()
            } else {
                input()
            }
        }
        .frame(width: SettingsMetrics.columnWidth, height: SettingsMetrics.pickerHeight, alignment: .topLeading)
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

@MainActor
final class SettingsSheetModel: ObservableObject {
    /// The sheet's fixed footprint, sized for the sidebar's project pages. A window shorter than it scales the modal down to
    /// fit (`ModalScaleView`). Content is anchored to the top (`alignment: .top` on the frame below), not centred.
    nonisolated static let sheetSize = CGSize(width: 1200, height: 940)

    @Published var state = RoleDefaultsSettingsModel()
    @Published var section = SettingsSection.modelsAndReasoning
    @Published var errorMessage: String?
    @Published private(set) var availability: AgentAvailability?
    @Published private var availabilityToggleRequestIDs: [String: Int] = [:]
    @Published private var availabilityUnverifiedAgents: Set<String> = []
    @Published private(set) var focusNonces: [String: [RoleDefaultField: Int]] = [:]
    @Published private(set) var sinkNonce = 0
    @Published private(set) var reviewerCommand: String
    /// The Watcher's command field is the page's focused stop: highlighted, and typed into only while `reviewerEditing`.
    @Published private(set) var reviewerFocused = false
    @Published private(set) var reviewerEditing = false
    @Published private(set) var reviewerFocusNonce = 0
    @Published private(set) var focusedSpriteSetting = TrackerSpriteSetting.attached
    @Published private var spriteSizes: [TrackerSpriteSetting: TrackerSpriteSize]
    let projects: SettingsProjectsModel
    let projectSettings: ProjectSettingsModel
    let memory: MemoryPageModel
    let tmux: TmuxSettingsPageModel
    /// The pages' changes redraw the sheet too, since its error row belongs to the sheet.
    private var childChanges: [AnyCancellable] = []

    private let mutationClient: ServeMutationSending
    private let modelClient: ServeModelSuggesting?
    private let effortClient: ServeReasoningEffortSuggesting?
    private let dismiss: () -> Void
    private let defaults: UserDefaults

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

    init(presentation: SettingsSheetPresentation, defaults: UserDefaults = .standard, dismiss: @escaping () -> Void) {
        mutationClient = presentation.mutationClient
        modelClient = presentation.modelClient
        effortClient = presentation.effortClient
        self.dismiss = dismiss
        self.defaults = defaults
        reviewerCommand = PullRequestReviewerPreference.command(in: defaults)
        spriteSizes = Dictionary(uniqueKeysWithValues: TrackerSpriteSetting.allCases.map { ($0, $0.size(in: defaults)) })
        let rowCount = RoleDefaultsSettingsModel.defaultAgents.count * RoleDefaultsSettingsModel.roles.count
        modelRequestIDs = Array(repeating: 0, count: rowCount)
        effortRequestIDs = Array(repeating: 0, count: rowCount)
        projects = SettingsProjectsModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient)
        projectSettings = ProjectSettingsModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient)
        memory = MemoryPageModel(runtime: presentation.runtime, mutationClient: presentation.mutationClient)
        tmux = TmuxSettingsPageModel(mutationClient: presentation.mutationClient, openEditor: presentation.openTmuxConfig)
        childChanges = [
            projects.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            projectSettings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            memory.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
        ]
        projects.onOpenProject = { [weak self] projectID in
            self?.selectSection(.project(projectID))
        }
        projectSettings.onMemoryOpened = { [weak self] in
            self?.close()
        }
        projectSettings.onDeleted = { [weak self] in
            self?.selectSection(.projects)
        }
    }

    /// A page's failed save, whichever page it came from, shows in the sheet's error row.
    var visibleError: String? {
        errorMessage ?? projects.errorMessage ?? projectSettings.errorMessage ?? memory.errorMessage
    }

    var isAvailabilityLoaded: Bool { availability != nil }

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
        return "Turning this off hides the agent from New Session and blocks launches. Running sessions stay available."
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

    func savedDefault(agent: String, role: String, field: RoleDefaultField) -> String {
        guard let value = availability?.agents.first(where: { $0.name == agent })?.defaults[role] else {
            return ""
        }
        return field == .model ? value.model : value.reasoningEffort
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
        reviewerFocused = next == .watcher
        reviewerEditing = false
        focusedSpriteSetting = .attached
        sinkNonce += 1
        section = next
        showFirstStop(of: next)
        if case .project(let projectID) = next, next != previous {
            projectSettings.show(projectID: projectID)
        }
        if next == .tmux { tmux.loadIfNeeded() }
    }

    /// Every page opens on its first stop, highlighted: Models on its master model, or on its agent switch while the agent is
    /// off; Projects, Memory and Tmux on their first row or action. A project's page, the tracker and the Watcher set their own.
    private func showFirstStop(of page: SettingsSection) {
        switch page {
        case .modelsAndReasoning:
            state.focusedRoleIndex = 0
            state.focusedField = .model
            focusedAvailabilityToggleAgent = canUseAvailability(for: state.selectedAgent) ? nil : state.selectedAgent
        case .projects:
            projects.showFirstRow()
        case .memory:
            memory.showFirstRow()
        case .tmux:
            tmux.showFirstAction()
        case .project, .tracker, .watcher:
            break
        }
    }

    func setReviewerCommand(_ command: String) {
        reviewerCommand = command
        PullRequestReviewerPreference.save(command, in: defaults)
    }

    func spriteSize(for setting: TrackerSpriteSetting) -> TrackerSpriteSize {
        spriteSizes[setting] ?? .standard
    }

    func setSpriteSize(_ size: TrackerSpriteSize, for setting: TrackerSpriteSetting) {
        focusedSpriteSetting = setting
        guard spriteSize(for: setting) != size else { return }
        spriteSizes[setting] = size
        setting.save(size, in: defaults)
    }

    /// The Watcher's command field gained or lost the keyboard: a click into it starts typing, and leaving it stops.
    func setReviewerEditing(_ editing: Bool) {
        guard section == .watcher else { return }
        reviewerFocused = true
        reviewerEditing = editing
    }

    /// Return on the command field: the field takes the typing.
    private func beginReviewerEditing() {
        reviewerFocused = true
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
        state.focusedRoleIndex = roleIndex
        state.focusedField = field
    }

    func selectTab(_ index: Int) {
        state.selectTab(index)
        focusedAvailabilityToggleAgent = canUseAvailability(for: state.selectedAgent) ? nil : state.selectedAgent
        sinkNonce += 1
    }

    private func moveTab(_ delta: Int) {
        state.moveTab(delta)
        focusedAvailabilityToggleAgent = canUseAvailability(for: state.selectedAgent) ? nil : state.selectedAgent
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
        SettingsKeyState(page: section, editing: isEditingFocusedStop, arranging: projects.isArranging)
    }

    /// Whether the focused stop takes typed text now: a model or reasoning search, a project's name being typed in or its
    /// colour search, or the Watcher's command being typed in.
    private var isEditingFocusedStop: Bool {
        switch section {
        case .modelsAndReasoning:
            return state.pickerMode == .search
        case .project:
            return projectSettings.isEditing
        case .watcher:
            return reviewerEditing
        case .projects, .memory, .tracker, .tmux:
            return false
        }
    }

    /// Runs a page's command on its focused stop.
    private func perform(_ command: SettingsKeyCommand) {
        switch command {
        case .activate:
            activateFocusedStop()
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

    /// Return on the focused stop: it opens, toggles, runs, or enters its field or search. Return on a field or search that
    /// already takes the typing ends it, as Esc does.
    private func activateFocusedStop() {
        if isEditingFocusedStop {
            leaveEditing()
            return
        }
        switch section {
        case .modelsAndReasoning:
            if isAvailabilityToggleFocused(for: state.selectedAgent) {
                setAgentEnabled(state.selectedAgent, enabled: !isAgentEnabled(state.selectedAgent))
            } else {
                search(role: RoleDefaultsSettingsModel.roles[state.focusedRoleIndex], field: state.focusedField)
            }
        case .projects:
            projects.submit()
        case .project:
            projectSettings.activate()
        case .memory:
            memory.submit()
        case .tracker:
            break
        case .watcher:
            beginReviewerEditing()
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
    /// ends, and the Watcher's command stops taking the typing.
    private func leaveEditing() {
        guard isEditingFocusedStop else {
            return
        }
        switch section {
        case .modelsAndReasoning:
            applyPickerCommand(.endSearch)
        case .project:
            projectSettings.leaveEditing()
            sinkNonce += 1
        case .watcher:
            endReviewerEditing()
        case .projects, .memory, .tracker, .tmux:
            break
        }
    }

    /// j and k (and ⇧⌘J, ⇧⌘K): the next or previous stop on the page.
    private func moveStop(_ delta: Int) {
        switch section {
        case .modelsAndReasoning:
            moveModelsFocus(delta)
        case .projects:
            projects.moveHighlight(by: delta)
        case .project:
            sinkNonce += 1
            projectSettings.moveStop(by: delta)
        case .memory:
            memory.moveHighlight(by: delta)
        case .tmux:
            tmux.moveFocus(delta)
        case .tracker:
            moveSpriteSettingFocus(delta)
        case .watcher:
            // The command field is the page's only stop.
            break
        }
    }

    /// h and l (and ⇧⌘H, ⇧⌘L): the focused stop's value. A stop with no value takes the key and does nothing.
    private func changeValue(_ delta: Int) {
        switch section {
        case .modelsAndReasoning:
            cycleFocusedValue(delta)
        case .tracker:
            setSpriteSize(spriteSize(for: focusedSpriteSetting).stepped(by: delta), for: focusedSpriteSetting)
        case .project:
            projectSettings.cycleColor(delta)
        case .memory:
            memory.cycle(delta)
        case .projects, .tmux, .watcher:
            break
        }
    }

    /// The Models stops, top to bottom: the master's model and reasoning, the worker's, then the agent switch, and round again.
    private func moveModelsFocus(_ delta: Int) {
        state.endPickerSearch()
        let agent = state.selectedAgent
        guard canUseAvailability(for: agent) else {
            focusedAvailabilityToggleAgent = agent
            sinkNonce += 1
            return
        }
        let current = state.focusedRoleIndex * 2 + (state.focusedField == .model ? 0 : 1)
        if focusedAvailabilityToggleAgent == agent {
            focusedAvailabilityToggleAgent = nil
            let target = delta > 0 ? 0 : RoleDefaultsSettingsModel.focusableFieldCount - 1
            state.focusedRoleIndex = target / 2
            state.focusedField = target.isMultiple(of: 2) ? .model : .effort
        } else if (delta < 0 && current == 0) || (delta > 0 && current == RoleDefaultsSettingsModel.focusableFieldCount - 1) {
            focusedAvailabilityToggleAgent = agent
        } else {
            state.moveFocus(delta)
        }
        sinkNonce += 1
    }

    /// The Tracker's two sizes, in order and wrapping: j and k move the highlight between them.
    private func moveSpriteSettingFocus(_ delta: Int) {
        let all = TrackerSpriteSetting.allCases
        let index = all.firstIndex(of: focusedSpriteSetting) ?? 0
        focusedSpriteSetting = all[((index + delta) % all.count + all.count) % all.count]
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
        case .modelsAndReasoning:
            return handlePickerKey(press)
        case .project:
            return projectSettings.handleColorKey(press)
        case .projects, .memory, .tracker, .watcher, .tmux:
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
