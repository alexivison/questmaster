import AppKit
import QuestmasterCore
import SwiftUI

#if DEBUG
extension RenderPreview {
    /// The Quest Log design's own quests (user-quests-modal-v2.svg), newest first within each project.
    static let questLogWindow = CGSize(width: 1440, height: 900)

    /// A list with a realistic mix: three projects with tags on some of their quests, a few without a project, and
    /// some untagged. The first dotfiles quest carries a body (the page's titled layout).
    private static func questLogQuests(longBody: Bool = false) -> [QuestItem] {
        let rows: [(project: String, title: String, types: [String], size: String)] = [
            ("dotfiles", "Add more meta data to shell sessions", ["improvement"], "M"),
            ("dotfiles", "Restore terminal settings on login", ["bug"], "S"),
            ("dotfiles", "Share editor configs across devices", [], ""),
            ("dotfiles", "Remove unused environment variables", ["cleanup"], "S"),
            ("questmaster", "Track milestones for active quests", ["feature", "research"], "L"),
            ("questmaster", "Sort adventures by upcoming deadline", ["bug"], "S"),
            ("questmaster", "Assign party roles to teammates", ["decision"], "M"),
            ("questmaster", "Archive completed quest campaigns", [], ""),
            ("scry", "Search notes with exact phrases", ["bug", "improvement"], "S"),
            ("scry", "Filter results by source and date", [], ""),
            ("scry", "Save frequently used search filters", ["feature"], "M"),
            ("", "Pick a name for the pairing channel", ["decision"], "S"),
            ("", "Jot down the Friday demo", [], ""),
        ]
        var body = """
        The idea is to make questmaster also work well as a tmux session handler

        - If possible, connect the questmaster session name to the tmux session name
        - Use the Questmaster App logo in the place where the agent icon is
        - Maybe use different corner ornements?
        """
        if longBody {
            body += "\n\n" + (1...40).map { "- Step \($0): keep going until the page has to scroll" }.joined(separator: "\n")
        }
        var perProject: [String: Int] = [:]
        return rows.enumerated().map { index, row in
            let number = perProject[row.project, default: 0]
            perProject[row.project] = number + 1
            return QuestItem(
                id: "\(row.project.isEmpty ? "none" : row.project)-\(number)",
                content: index == 0 ? "\(row.title)\n\n\(body)" : row.title,
                types: row.types,
                size: row.size,
                projectID: row.project,
                projectName: row.project,
                createdAt: String(format: "2026-09-%02dT10:00:00Z", 28 - index),
                updatedAt: String(format: "2026-09-%02dT10:00:00Z", 28 - index)
            )
        }
    }

    /// `tab` selects a project tab, as a click or `]` would; `selecting` selects a quest.
    static func questLogStore(longBody: Bool = false, empty: Bool = false, selecting id: String? = nil, tab projectID: String? = nil, attachments: Bool = false, focusAttachment: Bool = false) -> QuestLogStore {
        let store = QuestLogStore()
        var quests = empty ? [] : questLogQuests(longBody: longBody)
        if attachments, !quests.isEmpty { quests[0].attachments = questPreviewAttachments }
        store.sync(
            quests: quests,
            repos: [],
            projects: settingsProjects.map { TrackerProject(id: $0.name, name: $0.name, color: $0.color) }
        )
        if let projectID, let index = store.projectTabs.firstIndex(where: { $0.projectID == projectID }) {
            store.selectTab(index + 1)
        }
        if let id {
            store.select(id)
        } else if attachments, let first = quests.first {
            store.select(first.id)
        }
        if focusAttachment { store.moveAttachment(1) }
        return store
    }

    private static var questPreviewAttachments: [QuestAttachment] {
        ["class-wizard", "class-cleric", "class-ranger"].enumerated().map { index, resource in
            let path = AppSymbolStyle.resourceBundle().url(forResource: resource, withExtension: "png")?.path
                ?? "/tmp/example-app/\(resource).png"
            return QuestAttachment(id: "att-preview-\(index)", name: "filename.png", path: path, size: 1024)
        }
    }

    /// Quests across eight projects with names too long for the tab row, so it scrolls sideways; the last tab is selected.
    static func questLogOverflowStore() -> QuestLogStore {
        let store = QuestLogStore()
        store.sync(
            quests: (1...8).map { QuestItem(id: "t\($0)", content: "Quest \($0)", types: QuestTagType.allCases.map(\.rawValue), size: "L", projectID: "t\($0)", projectName: "a-long-project-name-\($0)") },
            repos: []
        )
        store.selectTab(store.tabTitles.count - 1)
        return store
    }

    /// A filter holding the tokens, each typed and accepted as the field takes it; `typing` leaves an unfinished
    /// query in the field so its suggestions open.
    @MainActor
    static func questLogFilter(tokens: [String] = [], typing: String? = nil) -> QuestLogFilter {
        let filter = QuestLogFilter()
        filter.update(tracker: TrackerSnapshot(repos: [], quests: questLogQuests()))
        for token in tokens {
            filter.setQuery(token)
            filter.acceptSuggestion()
        }
        if let typing {
            filter.setQuery(typing)
        }
        return filter
    }

    /// The Quest Log over the main shell, as the window draws it.
    @MainActor
    static func questLogWindowView() -> NSView {
        let size = CGSize(width: 1400, height: 900)
        let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
        let stack = InWindowModalStack()
        stack.presentQuestLog(questLogModal(questLogStore()))
        (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
        return shell
    }

    /// The New Session form in one of the design's states (new-session-init.svg, new-session.svg), or
    /// on a model that reports no effort levels.
    enum NewSessionPreview {
        case initial
        case agentsLoading
        case agentsDisabled
        case agentAvailabilityFailed
        /// Searching the model field ("opus" typed, its match listed).
        case filled
        /// The model field focused in SELECT: no list, e cycles the effort.
        case modelSelect
        /// The agent tab row focused.
        case tabsFocused
        case noEffort
        /// The title focused, the class on Random (the default) or chosen (cleric: six ⌃e from Random).
        case classRandom
        case classChosen
    }

    @MainActor
    static func newSessionView(_ preview: NewSessionPreview) -> some View {
        var model = NewSessionFormModel(initialPath: "", initialFocus: .path)
        let state = NewSessionViewState(model: model)
        // Stand-ins for what the serve models/reasoning_efforts topics resolve at runtime.
        let claudeModels = ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5"].map { SessionModelOption(modelID: $0) }
        let levels = ["low", "medium", "high", "xhigh", "max"]
        switch preview {
        case .initial:
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "medium")
            state.paths.show([PreviewSamples.codeFolder, PreviewSamples.codeFolder + "/Scry", PreviewSamples.codeFolder + "/Questmaster"])
        case .agentsLoading:
            model.beginAgentAvailabilityLoad()
        case .agentsDisabled:
            model.setEnabledAgents([])
        case .agentAvailabilityFailed:
            model.failAgentAvailabilityLoad()
        case .filled:
            model.path = PreviewSamples.codeFolder
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .model
            model.startModelSearch(.seed("o"))
            model.typeModel("opus")
        case .modelSelect:
            model.path = PreviewSamples.codeFolder
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .model
        case .tabsFocused:
            model.path = PreviewSamples.codeFolder
            model.setModelOptions(claudeModels, defaultModel: "claude-sonnet-5-5")
            model.setEffortOptions(levels, defaultLevel: "medium")
            model.focusedField = .agent
        case .noEffort:
            model.path = PreviewSamples.codeFolder + "/questmaster"
            model.focusedField = .agent
            model.cycleSelection(-1)
            model.setModelOptions([SessionModelOption(modelID: "local-model")], defaultModel: "local-model")
            model.setEffortOptions([])
            model.focusedField = .model
        case .classRandom, .classChosen:
            model.path = PreviewSamples.codeFolder
            model.title = "PR Reviews"
            model.setModelOptions(claudeModels, defaultModel: "claude-opus-5-5")
            model.setEffortOptions(levels, defaultLevel: "xhigh")
            model.focusedField = .title
            if preview == .classChosen {
                for _ in 0..<6 {
                    model.cycleSessionClass()
                }
            }
        }
        state.model = model
        return newSessionRoot(state)
    }

    /// color-input.svg's state: the search emptied, the list open on orange, teal and magenta, and the
    /// swatch on the selected indigo; or, `previewing`, after ↓ to teal.
    @MainActor
    static func colorInputView(previewing: Bool) -> some View {
        var model = ColorFieldModel(colors: ["orange", "teal", "magenta", "indigo"], selected: "indigo")
        model.startSearch(.seed(""))
        if previewing {
            model.moveHighlight(1)
        }
        return ColorField(model: .constant(model), focusNonce: 0, focused: true, onClickText: {}, onSwatchClick: {})
            .frame(width: 500)
            .padding(.leading, 2)
            .frame(width: 504, height: 151, alignment: .topLeading)
            .floatingDropdownHost()
            .background(AppPalette.panel.swiftUI)
    }

    /// An edit sheet at the top of a canvas tall enough for its colour list, which hangs past the sheet.
    static let editCanvas = CGSize(width: ModalFormMetrics.editWidth, height: 300)

    @MainActor
    static func editSheetCanvas<Sheet: View>(_ sheet: Sheet) -> some View {
        sheet
            .frame(width: editCanvas.width, height: editCanvas.height, alignment: .top)
            .background(AppPalette.window.swiftUI)
    }

    @MainActor
    private static func newSessionRoot(_ state: NewSessionViewState) -> some View {
        NewSessionRootView(
            state: state,
            onFocusChanged: { _ in },
            onPathChanged: {},
            onModelChanged: {},
            onSelectPath: { _ in },
            onSelectModel: { _ in },
            onSelectAgent: { _ in },
            onCycleEffort: {},
            onCycleClass: {},
            onCreate: {},
            onCancel: {}
        )
        .frame(width: NewSessionSheetModel.sheetSize.width, height: NewSessionSheetModel.sheetSize.height)
        .scoopedPanel()
    }

    /// `loading` leaves every picker's options unanswered, so each shows its skeleton.
    @MainActor
    static func settingsView(loading: Bool = false, searchField: RoleDefaultField? = nil, disabledAgent: String? = nil) -> some View {
        let modelClient: ServeModelSuggesting = loading ? SettingsPreviewStalledClient() : SettingsPreviewModelClient()
        let effortClient: ServeReasoningEffortSuggesting = loading ? SettingsPreviewStalledClient() : SettingsPreviewEffortClient()
        let mutationClient = SettingsPreviewMutationClient(disabledAgent: disabledAgent)
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: mutationClient,
                modelClient: searchField != nil ? nil : modelClient,
                effortClient: searchField != nil ? nil : effortClient,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.applyAvailability(mutationClient.configuration)
        if let searchField {
            for role in RoleDefaultsSettingsModel.roles {
                model.state.setModelOptions([
                    SessionModelOption(modelID: "example-standard"),
                    SessionModelOption(modelID: "example-fast"),
                    SessionModelOption(modelID: "example-provider/example-extended-20260101", reportedName: "Example Extended"),
                ], defaultModel: "example-standard", agent: model.state.selectedAgent, role: role)
                model.state.setEffortOptions(["low", "medium", "high", "max"], defaultLevel: "medium", agent: model.state.selectedAgent, role: role)
            }
            model.search(role: "master", field: searchField)
        }
        return SettingsSheetView(model: model)
    }

    @MainActor
    static func tmuxSettingsView() -> some View {
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.tmux.details = TmuxSettingsModel(status: TmuxConfigStatus(
            config: "/tmp/example/tmux/questmaster.conf", enforced: "/tmp/example/tmux/enforced.questmaster.conf",
            effectiveLabel: "questmaster", running: true, startedUnix: 1_793_872_800, sessions: 1,
            editedSinceStart: true, enforcedPending: true, templateVersion: 1, builtinTemplateVersion: 3
        ))
        model.selectSection(.tmux)
        return SettingsSheetView(model: model)
    }

    /// A Settings page opened on `section`, over the preview's stand-in clients: the Display page, which the fixtures above
    /// don't open.
    @MainActor
    static func settingsSectionView(_ section: SettingsSection) -> some View {
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: RuntimeStore(sourceLabel: "preview")
            ),
            dismiss: {}
        )
        model.selectSection(section)
        return SettingsSheetView(model: model)
    }

    /// settings-projects-mock.png's projects, with their colours; the paths sit under this machine's home directory, so
    /// they show as `~`.
    static let settingsProjects: [TrackerProject] = {
        let home = NSHomeDirectory()
        return [
            TrackerProject(id: "repo-code", name: "Code", defaultName: "Code", path: home + "/Code", color: "sky"),
            TrackerProject(id: "repo-dotfiles", name: "dotfiles", defaultName: "dotfiles", path: home + "/Code/dotfiles", color: "lime"),
            TrackerProject(id: "repo-questmaster", name: "questmaster", defaultName: "questmaster", path: home + "/Code/questmaster", color: "orange"),
            TrackerProject(id: "repo-scry", name: "scry", defaultName: "scry", path: home + "/Code/scry", color: "violet"),
            TrackerProject(id: "repo-portfolio", name: "portfolio", defaultName: "github.io", path: home + "/Code/alexivison.github.io", color: "teal"),
        ]
    }()

    /// Edit Project shows the name and colour; Add Project the path above them.
    static func projectEditSize(fields: Int) -> CGSize {
        CGSize(width: ModalFormMetrics.editWidth, height: ModalFormMetrics.height(fields: fields))
    }

    /// Folders that hold sessions but belong to no project: one with several sessions, one with a single session, and one
    /// under home, so the paths show as `~`.
    static let settingsUnlistedFolders: [TrackerUnlistedFolder] = {
        let home = NSHomeDirectory()
        return [
            TrackerUnlistedFolder(path: home + "/Code/scratch-notes", sessionCount: 3),
            TrackerUnlistedFolder(path: home + "/Downloads/build-logs", sessionCount: 1),
            TrackerUnlistedFolder(path: "/opt/tools/exports", sessionCount: 2),
        ]
    }()

    /// The Projects section with the second project highlighted, and arrange mode on when `arranging`.
    @MainActor
    static func projectsSettingsView(arranging: Bool = false, folders: [TrackerUnlistedFolder] = []) -> some View {
        let runtime = RuntimeStore(sourceLabel: "preview")
        runtime.apply(RuntimeUpdate(tracker: TrackerSnapshot(repos: [], projects: settingsProjects, unlistedFolders: folders)))
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(
                mutationClient: SettingsPreviewMutationClient(),
                modelClient: nil,
                effortClient: nil,
                runtime: runtime
            ),
            dismiss: {}
        )
        model.selectSection(.projects)
        if arranging {
            model.projects.highlightRow(2)
            model.projects.beginArrange()
        }
        return SettingsSheetView(model: model)
    }

    /// The states the instructions pages are rendered in.
    enum InstructionsPreviewState {
        /// Files read, nothing typed.
        case clean
        /// Text typed over the file, not saved.
        case dirty
        /// Text typed over a file that then changed on disk.
        case conflict
    }

    /// A runtime for the instructions pages: one master attached, so Open in editor is enabled, a general Master file, and the
    /// third project with a shared file. The revs say which text the files hold.
    @MainActor
    private static func instructionsPreviewRuntime(masterRev: String = "m1", projectRev: String = "p1") -> RuntimeStore {
        let runtime = RuntimeStore(sourceLabel: "preview", currentTerminalSessionID: "qm-m1")
        apply(instructionsPreviewSnapshot(masterRev: masterRev, projectRev: projectRev), to: runtime)
        return runtime
    }

    @MainActor
    private static func apply(_ update: RuntimeUpdate, to runtime: RuntimeStore) {
        runtime.apply(update)
    }

    @MainActor
    private static func instructionsPreviewSnapshot(masterRev: String, projectRev: String) -> RuntimeUpdate {
        let master = TrackerSession(id: "qm-m1", title: "Main", repoName: "example-app", role: "master", parentID: "")
        let projects = settingsProjects.enumerated().map { index, project in
            TrackerProject(
                id: project.id,
                name: project.name,
                defaultName: project.defaultName,
                path: project.path,
                color: project.color,
                instructions: index == 2 ? InstructionsPresence(shared: true) : .none,
                instructionsRevs: index == 2 ? InstructionsRevs(shared: projectRev) : .none
            )
        }
        return RuntimeUpdate(tracker: TrackerSnapshot(
            repos: [TrackerRepo(id: "example-app", name: "example-app", color: "indigo", sessions: [master])],
            projects: projects,
            unlistedFolders: [],
            instructions: InstructionsPresence(master: true),
            instructionsRevs: InstructionsRevs(master: masterRev)
        ))
    }

    /// Settings > Instructions: the three general slots, the keys on the Master field. `dirty` has unsaved text typed over the
    /// Master file; `conflict` has the Master file changed on disk under that text.
    @MainActor
    static func instructionsSettingsView(_ state: InstructionsPreviewState = .clean) -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        model.selectSection(.instructions)
        model.instructionsPage.moveStop(by: 1)
        let settle: (NSView) -> Void = { _ in
            guard state != .clean else {
                return
            }
            model.instructionsPage.actions.setText(InstructionsPreviewClient.masterText + "Prefer a failing test first.\n", audience: .master, scope: .general)
            if state == .conflict {
                client.masterChangedOnDisk()
                apply(instructionsPreviewSnapshot(masterRev: "m2", projectRev: "p1"), to: runtime)
            }
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// The Projects list while a project's instructions have unsaved text: the gold dot on its row and on the Projects tab.
    @MainActor
    static func projectsDirtyView() -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        // The slot is read when its page opens; the text is typed over it, and the list shown, once the read has landed.
        model.selectSection(.project(settingsProjects[2].id))
        let settle: (NSView) -> Void = { _ in
            model.projectSettings.instructions.setText(
                InstructionsPreviewClient.projectText + "Open draft PRs only.\n", audience: .shared, scope: model.projectSettings.instructionsScope
            )
            model.selectSection(.projects)
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// A project's settings page, with the third project open: its one Shared instructions field, with the keys on it.
    @MainActor
    static func projectSettingsView(_ state: InstructionsPreviewState = .clean) -> (view: some View, settle: (NSView) -> Void) {
        let client = InstructionsPreviewClient()
        let runtime = instructionsPreviewRuntime()
        let model = SettingsSheetModel(
            presentation: SettingsSheetPresentation(mutationClient: client, modelClient: nil, effortClient: nil, runtime: runtime),
            dismiss: {}
        )
        model.selectSection(.project(settingsProjects[2].id))
        model.projectSettings.moveStop(by: 2)
        let settle: (NSView) -> Void = { _ in
            guard state != .clean else {
                return
            }
            model.projectSettings.instructions.setText(
                InstructionsPreviewClient.projectText + "Open draft PRs only.\n", audience: .shared, scope: model.projectSettings.instructionsScope
            )
            if state == .conflict {
                client.projectChangedOnDisk()
                apply(instructionsPreviewSnapshot(masterRev: "m1", projectRev: "p2"), to: runtime)
            }
        }
        return (SettingsSheetView(model: model), settle)
    }

    /// The Add Project sheet, with no path typed yet.
    @MainActor
    static func projectEditView() -> some View {
        ProjectEditSheetView(
            presentation: ProjectEditPresentation(draft: ProjectEditDraft.adding(), mutationClient: SettingsPreviewMutationClient()),
            dismiss: {}
        )
    }

    enum NewQuestPreview {
        /// new-quest-init.svg: empty.
        case empty
        /// new-quest.svg: a path typed, its directories listed.
        case typingPath
        /// user-new-quest-project-search.png: "questm" typed, the matching project listed.
        case searchingProjects
        /// edit-quest-no-tags.png: Edit Quest for a quest with no types and no size.
        case editNoTags
        /// edit-quest-tags.png: three types chosen and a size, the types field not focused.
        case editTagged
        /// edit-quest-tags-open.png: the types field focused with no query: its dropdown lists the types still open.
        case editTagsOpen
        /// edit-quest-tags-search.png: the types field focused with "e" typed: the dropdown lists the open types it matches.
        case editTagsSearching
        /// edit-quest-all-types.png: every type chosen, so the dropdown has no rows and does not show.
        case editAllTypes
        /// edit-quest-size-focused.png: the size select focused, reading "Size: M".
        case editSizeFocused

        /// The quest's tags for an Edit Quest preview; nil for New Quest.
        var editedTags: (types: [String], size: String)? {
            switch self {
            case .empty, .typingPath, .searchingProjects:
                return nil
            case .editNoTags:
                return (types: [], size: "")
            case .editTagged, .editTagsOpen, .editTagsSearching, .editSizeFocused:
                return (types: ["bug", "feature", "research"], size: "M")
            case .editAllTypes:
                return (types: QuestTagType.allCases.map(\.rawValue), size: "L")
            }
        }
    }

    @MainActor
    static func newQuestSheetView(_ preview: NewQuestPreview = .empty, attachments: Bool = false, focusAttachment: Bool = false, attachmentNames: [String]? = nil) -> some View {
        let code = (NSHomeDirectory() as NSString).appendingPathComponent("Code")
        let projects = ["questmaster", "scry", "dotfiles"].map { name in
            NewQuestProjectOption(projectID: "\(code)/\(name)/.git", projectPath: "\(code)/\(name)", projectName: name)
        }
        let edited = preview.editedTags
        let sheet = NewQuestSheetModel(
            presentation: NewQuestSheetPresentation(
                projects: projects,
                initialProject: edited == nil ? nil : projects[0],
                initialContent: preview == .empty ? "" : "Add more meta data to shell sessions",
                initialTypes: edited?.types ?? [],
                initialSize: edited?.size ?? "",
                initialAttachments: attachments && edited != nil ? Array(questPreviewAttachments.prefix(2)) : [],
                questID: edited == nil ? "" : "qst-1",
                sessionID: "",
                mutationClient: SettingsPreviewMutationClient(),
                directoryClient: nil,
                onSuccess: {}
            ),
            dismiss: {}
        )
        if attachments {
            let pending = edited == nil ? questPreviewAttachments : Array(questPreviewAttachments.suffix(1))
            sheet.form.addAttachmentPaths(pending.map(\.path))
        }
        if let attachmentNames {
            sheet.form.addAttachmentPaths(attachmentNames.map { "/tmp/example-app/\($0)" })
            sheet.focusAttachment(.chooseFiles)
        }
        if focusAttachment, let first = sheet.form.attachments.first { sheet.focusAttachment(.stored(first.id)) }
        switch preview {
        case .empty, .editNoTags, .editTagged, .editAllTypes:
            break
        case .typingPath:
            // The home directory, with its last letters still to type.
            sheet.form.startProjectSearch(.seed(String(NSHomeDirectory().dropLast(5))))
            sheet.paths.show([PreviewSamples.codeFolder, PreviewSamples.codeFolder + "/Scry", PreviewSamples.codeFolder + "/Questmaster"])
        case .searchingProjects:
            sheet.form.startProjectSearch(.seed("questm"))
        case .editTagsOpen:
            sheet.form.focusedField = .tags
        case .editTagsSearching:
            sheet.form.focusedField = .tags
            sheet.form.tags.typeQuery("e")
        case .editSizeFocused:
            sheet.form.focusedField = .size
        }
        return NewQuestSheetView(model: sheet)
    }

    @MainActor
    static func newSessionSheetView(title: String = "", path: String = PreviewSamples.codeFolder + "/questmaster") -> some View {
        let presenter = NewSessionSheetPresenter()
        presenter.present(initialPath: path, initialTitle: title, mutationClient: NewSessionPreviewMutationClient(), directoryClient: nil, onSuccess: { _ in })
        return NewSessionSheetView(presentation: presenter.presentation!, dismiss: {})
    }

    @MainActor
    static func recordQuestLogAnimations(to dir: String) {
        let size = CGSize(width: 1400, height: 900)
        let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
        let stack = InWindowModalStack()
        (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
        // The Quest Log at its fit is 1280 x 860 in this window: the crop takes all of it, with the scrim around.
        recordAnimation("quest-log-open-gif", root: shell, size: size, crop: CGRect(x: 40, y: 10, width: 1320, height: 880), duration: 0.75 * Motion.slowdown, capturesLayers: true, to: dir) {
            stack.presentQuestLog(questLogModal(questLogStore()))
        }
    }

    /// The real window with `modal` presented the way the app presents it: the shell and the in-window modal
    /// host, with `modal` on top of the stack (pushed after the Quest Log when `overQuestLog`).
    @MainActor
    static func modalWindowView(size: CGSize = CGSize(width: 1400, height: 900), overQuestLog: Bool = false, _ modal: some View) -> NSView {
        let shell = shellWithHeaderView(size: size, trackerVisible: true, dockVisible: true)
        let stack = InWindowModalStack()
        if overQuestLog {
            stack.presentQuestLog(questLogModal(questLogStore()))
        }
        stack.present(id: "preview", AnyView(modal))
        (shell as? ShellRootContainerView)?.addOverlay(InWindowModalHost(stack: stack))
        return shell
    }

    @MainActor
    private static func questLogModal(_ store: QuestLogStore) -> QuestLogModal {
        store.open()
        return QuestLogModal(store: store, filter: questLogFilter(), pageScroll: QuestLogPageScroll(), onCommand: { _ in })
    }

    static func confirmationView() -> some View {
        DestructiveConfirmationSheetView(
            spec: .deleteSession(sessionID: "qm-1783901769"),
            onDecision: { _ in }
        )
    }
}

/// Stand-in clients for `settingsView()` — same idea as `newSessionView()`'s
/// manually-seeded state, but the Settings sheet owns its client references
/// directly rather than accepting pre-populated state, so previewing it means
/// answering the sheet's own fetches with a plausible model/effort per agent.
private final class SettingsPreviewMutationClient: ServeMutationSending {
    let configuration: AgentAvailability

    init(disabledAgent: String? = nil) {
        let defaults: [String: [String: AgentAvailability.RoleDefault]] = [
            "claude": [
                "master": AgentAvailability.RoleDefault(model: "claude-opus-5-5", reasoningEffort: "xhigh"),
                "worker": AgentAvailability.RoleDefault(model: "claude-haiku-5-5", reasoningEffort: "high"),
            ],
            "codex": ["master": AgentAvailability.RoleDefault(model: "gpt-6-sol", reasoningEffort: "high")],
            "pi": ["master": AgentAvailability.RoleDefault(model: "local-model", reasoningEffort: "high")],
        ]
        configuration = AgentAvailability(agents: RoleDefaultsSettingsModel.defaultAgents.map { agent in
            AgentAvailability.Entry(name: agent, enabled: agent != disabledAgent, defaults: defaults[agent] ?? [:])
        })
    }

    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        switch request.method {
        case "agent_availability":
            let agents = configuration.agents.map { entry in
                [
                    "name": entry.name,
                    "enabled": entry.enabled,
                    "defaults": entry.defaults.mapValues { ["model": $0.model, "reasoning_effort": $0.reasoningEffort] },
                ] as [String: Any]
            }
            completion(.success(ServeMutationAck(data: ["agents": agents])))
        case "agent_availability.set":
            completion(.success(ServeMutationAck(data: [
                "agent": request.data["agent"] ?? "",
                "enabled": request.data["enabled"] == "true",
            ])))
        default:
            completion(.success(ServeMutationAck(data: nil)))
        }
    }
}

/// The instructions pages' backend: it answers reads with invented text and rev, and a write with a new rev.
/// `masterChangedOnDisk` and `projectChangedOnDisk` change a file the way another writer would.
private final class InstructionsPreviewClient: ServeMutationSending {
    static let masterText = "Prefer small, reviewable changes.\nAsk the master before choosing a design.\n"
    static let projectText = "This project builds with Go and SwiftUI.\nRun the linters before opening a PR.\n"
    private static let workerDefault = "Work only the assigned task.\nReport the result and the checks you ran.\n"

    private var master = (text: InstructionsPreviewClient.masterText, rev: "m1")
    private var project = (text: InstructionsPreviewClient.projectText, rev: "p1")
    private let fallback = SettingsPreviewMutationClient()

    func masterChangedOnDisk() {
        master = (text: "Prefer small, reviewable changes.\nAsk the master before choosing a design.\nKeep commits focused.\n", rev: "m2")
    }

    func projectChangedOnDisk() {
        project = (text: "This project builds with Go and SwiftUI.\nRun the linters and the tests before opening a PR.\n", rev: "p2")
    }

    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        guard request.method == "instructions.read" else {
            fallback.send(request, completion: completion)
            return
        }
        let audience = request.data["audience"] ?? ""
        var text = ""
        var rev = ""
        var isDefault = false
        switch (audience, request.data["project_id"]) {
        case ("master", nil):
            (text, rev) = master
        case ("worker", nil):
            text = Self.workerDefault
            isDefault = true
        case ("shared", .some):
            (text, rev) = project
        default:
            break
        }
        completion(.success(ServeMutationAck(data: [
            "audience": audience, "text": text, "exists": !rev.isEmpty, "default": isDefault,
            "rev": rev, "bytes": text.utf8.count, "limit_bytes": 8192,
        ])))
    }
}

private final class NewSessionPreviewMutationClient: ServeMutationSending {
    func send(_ request: ServeMutationRequest, completion: @escaping (Result<ServeMutationAck, Error>) -> Void) {
        guard request.method == "agent_availability" else {
            completion(.success(ServeMutationAck(data: ["session_id": "qm-preview"])))
            return
        }
        let agents: [[String: Any]] = NewSessionFormModel.defaultAgents.map { name in
            ["name": name, "enabled": true, "defaults": [String: Any]()]
        }
        completion(.success(ServeMutationAck(data: ["agents": agents])))
    }
}

private final class SettingsPreviewModelClient: ServeModelSuggesting {
    func suggestModels(
        agent: String,
        role: String,
        refresh: Bool,
        completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void
    ) {
        // settings-models.svg's values: Opus for the master, Haiku for the worker.
        let model = role == "worker" ? "claude-haiku-5-5" : "claude-opus-5-5"
        completion(.success(ModelSuggestionResponse(
            models: [SessionModelOption(modelID: model)],
            defaultModel: model
        )))
    }
}

/// A backend that never answers: the pickers stay on their skeletons.
private final class SettingsPreviewStalledClient: ServeModelSuggesting, ServeReasoningEffortSuggesting {
    func suggestModels(agent: String, role: String, refresh: Bool, completion: @escaping (Result<ModelSuggestionResponse, Error>) -> Void) {}

    func suggestReasoningEfforts(agent: String, role: String, model: String, completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void) {}
}

private final class SettingsPreviewEffortClient: ServeReasoningEffortSuggesting {
    func suggestReasoningEfforts(
        agent: String,
        role: String,
        model: String,
        completion: @escaping (Result<ReasoningEffortSuggestionResponse, Error>) -> Void
    ) {
        completion(.success(ReasoningEffortSuggestionResponse(
            efforts: ["low", "medium", "high", "xhigh"],
            defaultEffort: role == "worker" ? "high" : "xhigh"
        )))
    }
}
#endif
