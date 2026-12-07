import AppKit
import Combine
import QuestmasterCore
import SwiftUI

/// The Projects section's state: the highlighted row, arrange mode's copy of the order, the Add Project sheet it opens and
/// the error a failed save shows. A project opens its own settings page through `onOpenProject`. The rows come from the
/// runtime store, so they follow each snapshot.
@MainActor
final class SettingsProjectsModel: ObservableObject {
    /// Set while arrange mode is on: the local order the rows show, until Save or Cancel.
    @Published private(set) var arrangement: ProjectArrangement?
    /// The highlighted row outside arrange mode. Arranging keeps the highlight on `arrangement`.
    @Published private(set) var highlight = 0
    @Published var errorMessage: String?
    /// The Add Project sheet, a child of Settings while it is set.
    @Published var editing: ProjectEditPresentation?
    /// Opens a project's settings page, by its ID. The sheet sets it.
    var onOpenProject: ((String) -> Void)?

    private let runtime: RuntimeStore
    private let mutationClient: ServeMutationSending
    private let instructionsStore: InstructionsEditorStore
    private var storeChanges: AnyCancellable?

    init(runtime: RuntimeStore, mutationClient: ServeMutationSending, instructionsStore: InstructionsEditorStore) {
        self.runtime = runtime
        self.mutationClient = mutationClient
        self.instructionsStore = instructionsStore
        storeChanges = instructionsStore.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// The projects whose instructions slot has unsaved text: their rows show the gold dot.
    var dirtyProjectIDs: Set<String> {
        InstructionsDrafts.dirtyProjectIDs(instructionsStore.states)
    }

    /// The meta text at each project row's right end, by project ID.
    func rowMetas() -> [String: String] {
        let counts = ProjectRowMeta.sessionCounts(in: runtime.snapshot.tracker.repos)
        let dirty = dirtyProjectIDs
        return Dictionary(projectRows.map { project in
            (project.id, ProjectRowMeta.text(
                sessionCount: counts[project.id] ?? 0,
                hasInstructions: project.instructions.shared,
                hasDraft: dirty.contains(project.id)
            ))
        }, uniquingKeysWith: { first, _ in first })
    }

    var isArranging: Bool {
        arrangement != nil
    }

    /// The projects in the order the list shows them: the snapshot's, or the arranged copy while arranging.
    var projectRows: [TrackerProject] {
        let projects = runtime.snapshot.tracker.projects
        return arrangement?.projects(from: projects) ?? projects
    }

    /// The folders that hold sessions but belong to no project. Arranging hides them: the arrangement covers projects only.
    var folderRows: [TrackerUnlistedFolder] {
        isArranging ? [] : runtime.snapshot.tracker.unlistedFolders
    }

    /// Every row in the order the highlight moves through them: the projects, then the folders.
    var entries: [ProjectListEntry] {
        ProjectListEntry.list(projects: projectRows, folders: folderRows)
    }

    /// The highlighted row's index, held inside the rows as they are now.
    var highlightIndex: Int {
        ProjectListCursor.moved(from: arrangement?.highlight ?? highlight, by: 0, count: entries.count)
    }

    /// Highlights a row: a click on it, or the cursor's step.
    func highlightRow(_ index: Int) {
        if arrangement != nil {
            arrangement?.setHighlight(index)
        } else {
            highlight = ProjectListCursor.moved(from: index, by: 0, count: entries.count)
        }
    }

    func moveHighlight(by delta: Int) {
        highlightRow(highlightIndex + delta)
    }

    /// Opening the list puts the highlight on its first row. Arranging keeps its own highlight, so it is left alone.
    func showFirstRow() {
        guard !isArranging else {
            return
        }
        highlight = 0
    }

    /// Going back from a project's page highlights that project's row, so the cursor stays where it was. A project the list
    /// no longer shows keeps the first row the list opened on.
    func highlightProject(_ projectID: String) {
        guard !isArranging, let index = ProjectListEntry.index(ofProject: projectID, in: entries) else {
            return
        }
        highlight = index
    }

    /// Return on the highlighted row: Save while arranging, otherwise open the row (`editRow`).
    func submit() {
        if isArranging {
            saveArrange()
        } else {
            editRow(at: highlightIndex)
        }
    }

    /// Arrange mode starts from the snapshot's order, with the highlight where it is.
    func beginArrange() {
        guard !projectRows.isEmpty else {
            return
        }
        errorMessage = nil
        arrangement = ProjectArrangement(projectIDs: runtime.snapshot.tracker.projects.map(\.id), highlight: highlightIndex)
    }

    /// Cancel: the local order is dropped, and the highlight stays on the row it was on.
    func cancelArrange() {
        guard let arrangement else {
            return
        }
        highlight = arrangement.highlight
        self.arrangement = nil
        errorMessage = nil
    }

    func moveArrangedRow(at index: Int, by delta: Int) {
        highlightRow(index)
        arrangement?.moveHighlightedRow(by: delta)
    }

    /// Save sends the whole order. Nothing moved leaves arrange mode without a request.
    func saveArrange() {
        guard let saved = arrangement else {
            return
        }
        do {
            guard let request = try saved.reorderRequest() else {
                leaveArrange(saved)
                return
            }
            send(request) { [weak self] in
                self?.leaveArrange(saved)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Return or a click on a row: a project opens its settings page, and a folder opens Add Project with its path filled in.
    /// The Projects list edits nothing itself: a project's name, colour and memory are changed on its page.
    func editRow(at index: Int) {
        let entries = entries
        guard entries.indices.contains(index) else {
            return
        }
        highlightRow(index)
        switch entries[index] {
        case .project(let project):
            onOpenProject?(project.id)
        case .folder:
            openEdit(entries[index].addDraft)
        }
    }

    /// The add key and the header's +: Add Project, with the highlighted folder's path filled in.
    func addProject() {
        guard !isArranging else {
            return
        }
        openEdit(highlightedEntry?.addDraft ?? ProjectEditDraft.adding())
    }

    private var highlightedEntry: ProjectListEntry? {
        let entries = entries
        guard entries.indices.contains(highlightIndex) else {
            return nil
        }
        return entries[highlightIndex]
    }

    /// Ends arrange mode with the highlight where the arranged list left it.
    private func leaveArrange(_ saved: ProjectArrangement) {
        highlight = saved.highlight
        arrangement = nil
        errorMessage = nil
    }

    private func openEdit(_ draft: ProjectEditDraft) {
        errorMessage = nil
        editing = ProjectEditPresentation(draft: draft, mutationClient: mutationClient)
    }

    private func send(_ request: ServeMutationRequest, onSuccess: @escaping () -> Void) {
        mutationClient.send(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                switch result {
                case .success:
                    onSuccess()
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
