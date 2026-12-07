import Foundation
import QuestmasterCore

struct ProjectSettingsTests {
    static func run() {
        projectPageTitleIsTheBreadcrumbToProjects()
        cursorMovesAndHoldsAtTheEnds()
        arrangementMovesTheHighlightedRowAndHoldsAtTheEnds()
        arrangementIsDirtyOnlyWhileTheOrderDiffers()
        arrangementSendsTheWholeOrderOnlyWhenDirty()
        arrangementClampsItsStartingHighlight()
        arrangementReturnsTheSnapshotsProjectsInArrangedOrder()
        projectRowsKeepTheirCursorLook()
        editingAProjectWithoutAnOverrideShowsNoName()
        editingSendsOnlyTheFieldsThatChanged()
        editingClearsTheNameAndColourWithEmptyStrings()
        editingWithNoChangeSendsNothing()
        addingRequiresAPath()
        addingSendsThePathAndOnlyTheNameAndColourGiven()
        pathShortensTheHomeDirectoryAtAComponentBoundary()
        folderListFollowsTheProjectsAndHidesWhileArranging()
        projectRowIsFoundInTheListOrder()
        folderRowAddsWithItsPathFilled()
        folderSessionLabelCountsSessions()
        folderRowsDimUntilHighlighted()
        print("ProjectSettingsTests: all tests passed")
    }

    private static let projects = [
        TrackerProject(id: "repo-a", name: "alpha", defaultName: "alpha", path: "/Users/dev/Code/alpha", color: "blue"),
        TrackerProject(id: "repo-b", name: "beta", defaultName: "beta", path: "/Users/dev/Code/beta", color: ""),
        TrackerProject(id: "repo-c", name: "Gamma", defaultName: "gamma", path: "/Users/dev/Code/gamma", color: "green"),
    ]

    private static func projectPageTitleIsTheBreadcrumbToProjects() {
        let title = ProjectPageTitle(projectName: "Questmaster")
        expect(ProjectPageTitle.backLabel == "Projects", "the breadcrumb should link back to Projects")
        expect(title.projectName == "Questmaster", "the breadcrumb should carry the project's name")
        expect(title.text == "Projects / Questmaster", "the breadcrumb should read Projects / <name>, got \(title.text)")
    }

    private static func cursorMovesAndHoldsAtTheEnds() {
        expect(ProjectListCursor.moved(from: 0, by: 1, count: 3) == 1, "down should move one row")
        expect(ProjectListCursor.moved(from: 2, by: 1, count: 3) == 2, "down should hold at the last row")
        expect(ProjectListCursor.moved(from: 0, by: -1, count: 3) == 0, "up should hold at the first row")
        expect(ProjectListCursor.moved(from: 5, by: 0, count: 3) == 2, "an index past the end should clamp to the last row")
        expect(ProjectListCursor.moved(from: 1, by: 1, count: 0) == 0, "an empty list should hold at zero")
    }

    private static func arrangementMovesTheHighlightedRowAndHoldsAtTheEnds() {
        var arrangement = ProjectArrangement(projectIDs: ["a", "b", "c"], highlight: 0)
        arrangement.moveHighlightedRow(by: 1)
        expect(arrangement.projectIDs == ["b", "a", "c"], "moving down should swap the row with the one below")
        expect(arrangement.highlight == 1, "the highlight should follow the moved row")
        arrangement.moveHighlightedRow(by: -1)
        expect(arrangement.projectIDs == ["a", "b", "c"], "moving up should swap the row back")
        expect(arrangement.highlight == 0, "the highlight should follow the row back up")
        arrangement.moveHighlightedRow(by: -1)
        expect(arrangement.projectIDs == ["a", "b", "c"] && arrangement.highlight == 0, "moving the first row up should do nothing")
        arrangement.setHighlight(2)
        arrangement.moveHighlightedRow(by: 1)
        expect(arrangement.projectIDs == ["a", "b", "c"], "moving the last row down should do nothing")
    }

    private static func arrangementIsDirtyOnlyWhileTheOrderDiffers() {
        var arrangement = ProjectArrangement(projectIDs: ["a", "b"], highlight: 0)
        expect(!arrangement.isDirty, "a fresh arrangement should be clean")
        arrangement.moveHighlightedRow(by: 1)
        expect(arrangement.isDirty, "a moved row should make the arrangement dirty")
        arrangement.moveHighlightedRow(by: -1)
        expect(!arrangement.isDirty, "moving the row back should make the arrangement clean again")
    }

    private static func arrangementSendsTheWholeOrderOnlyWhenDirty() {
        var arrangement = ProjectArrangement(projectIDs: ["a", "b", "c"], highlight: 2)
        do {
            let clean = try arrangement.reorderRequest()
            expect(clean == nil, "a clean arrangement should send nothing")
            arrangement.moveHighlightedRow(by: -1)
            let request = try arrangement.reorderRequest()
            expect(request?.method == "project.reorder", "a dirty arrangement should send project.reorder")
            expect(request?.lists["project_ids"] == ["a", "c", "b"], "the reorder should carry the full arranged order")
        } catch {
            fail("reorder request threw: \(error)")
        }
    }

    private static func arrangementClampsItsStartingHighlight() {
        let arrangement = ProjectArrangement(projectIDs: ["a", "b"], highlight: 9)
        expect(arrangement.highlight == 1, "a starting highlight past the end should clamp to the last row")
        expect(ProjectArrangement(projectIDs: [], highlight: 3).highlight == 0, "an empty arrangement should keep the highlight at zero")
    }

    private static func arrangementReturnsTheSnapshotsProjectsInArrangedOrder() {
        var arrangement = ProjectArrangement(projectIDs: ["repo-a", "repo-b", "repo-c"], highlight: 0)
        arrangement.moveHighlightedRow(by: 1)
        expect(arrangement.projects(from: projects).map(\.id) == ["repo-b", "repo-a", "repo-c"], "the arranged rows should follow the arranged order")
        let shrunk = ProjectArrangement(projectIDs: ["repo-c", "gone", "repo-a"], highlight: 0)
        expect(shrunk.projects(from: projects).map(\.id) == ["repo-c", "repo-a"], "a project the snapshot no longer lists should drop out")
        arrangement.setHighlight(7)
        expect(arrangement.highlight == 2, "setHighlight should clamp into the rows")
    }

    private static func editingAProjectWithoutAnOverrideShowsNoName() {
        let draft = ProjectEditDraft.editing(projects[0])
        expect(draft.name.isEmpty && draft.initialName.isEmpty, "a project named after its folder should show the placeholder, not a name")
        expect(draft.defaultName == "alpha", "the placeholder should be the folder's name")
        expect(draft.color == "blue" && draft.path == "/Users/dev/Code/alpha", "the draft should start from the project's colour and path")
        let overridden = ProjectEditDraft.editing(projects[2])
        expect(overridden.name == "Gamma" && overridden.initialName == "Gamma", "a renamed project should show its override")
    }

    private static func editingSendsOnlyTheFieldsThatChanged() {
        var draft = ProjectEditDraft.editing(projects[0])
        draft.color = "red"
        do {
            let request = try draft.saveRequest()
            expect(request?.method == "project.update", "a recolour should send project.update")
            expect(request?.data["project_id"] == "repo-a" && request?.data["color"] == "red", "a recolour should send the project and its new colour")
            expect(request?.data["name"] == nil, "an unchanged name should be left out of the update")
        } catch {
            fail("recolour request threw: \(error)")
        }
        var renamed = ProjectEditDraft.editing(projects[1])
        renamed.name = "  Beta Site "
        do {
            let request = try renamed.saveRequest()
            expect(request?.data["name"] == "Beta Site", "a rename should send the trimmed name")
            expect(request?.data["color"] == nil, "an unchanged colour should be left out of the update")
        } catch {
            fail("rename request threw: \(error)")
        }
    }

    private static func editingClearsTheNameAndColourWithEmptyStrings() {
        var draft = ProjectEditDraft.editing(projects[2])
        draft.name = "   "
        draft.color = ""
        do {
            let request = try draft.saveRequest()
            expect(request?.data["name"] == "", "a cleared name should send an empty string to revert to the folder's")
            expect(request?.data["color"] == "", "a cleared colour should send an empty string")
        } catch {
            fail("clear request threw: \(error)")
        }
    }

    private static func editingWithNoChangeSendsNothing() {
        do {
            let first = try ProjectEditDraft.editing(projects[0]).saveRequest()
            let second = try ProjectEditDraft.editing(projects[2]).saveRequest()
            expect(first == nil, "an edit that changed nothing should send nothing")
            expect(second == nil, "an overridden name left alone should send nothing")
        } catch {
            fail("unchanged edit threw: \(error)")
        }
    }

    private static func addingRequiresAPath() {
        var draft = ProjectEditDraft.adding()
        draft.name = "Scratch"
        do {
            _ = try draft.saveRequest()
            fail("adding without a path should throw")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("path"), "adding without a path should name the path as missing")
        } catch {
            fail("unexpected error: \(error)")
        }
    }

    private static func addingSendsThePathAndOnlyTheNameAndColourGiven() {
        do {
            var draft = ProjectEditDraft.adding()
            draft.path = "~/Code/scratch"
            let bare = try draft.saveRequest()
            expect(bare?.method == "project.add" && bare?.data["path"] == "~/Code/scratch", "adding should send project.add with the path")
            expect(bare?.data["name"] == nil && bare?.data["color"] == nil, "a blank name and colour should be left out of an add")
            draft.name = "Scratch"
            draft.color = "Violet"
            let named = try draft.saveRequest()
            expect(named?.data["name"] == "Scratch" && named?.data["color"] == "violet", "an add should send the given name and colour")
        } catch {
            fail("add request threw: \(error)")
        }
    }

    private static func pathShortensTheHomeDirectoryAtAComponentBoundary() {
        let home = "/Users/dev"
        expect(ProjectPathDisplay.shortened("/Users/dev", homeDirectory: home) == "~", "the home directory itself should show as ~")
        expect(ProjectPathDisplay.shortened("/Users/dev/Code/alpha", homeDirectory: home) == "~/Code/alpha", "a path under home should show from ~")
        expect(ProjectPathDisplay.shortened("/Users/devops/Code", homeDirectory: home) == "/Users/devops/Code", "a sibling sharing the home's prefix should not shorten")
        expect(ProjectPathDisplay.shortened("/opt/tools", homeDirectory: home) == "/opt/tools", "a path outside home should show unchanged")
        expect(ProjectPathDisplay.shortened("/Users/dev/Code", homeDirectory: "/Users/dev/") == "~/Code", "a home with a trailing slash should shorten the same way")
    }

    private static let folders = [
        TrackerUnlistedFolder(path: "/Users/dev/scratch", sessionCount: 2),
        TrackerUnlistedFolder(path: "/opt/notes", sessionCount: 1),
    ]

    private static func folderListFollowsTheProjectsAndHidesWhileArranging() {
        let entries = ProjectListEntry.list(projects: projects, folders: folders)
        expect(
            entries.map(\.id) == ["project:repo-a", "project:repo-b", "project:repo-c", "folder:/Users/dev/scratch", "folder:/opt/notes"],
            "the projects should come first, then the folders, as one highlight order"
        )
        expect(ProjectListEntry.list(projects: projects, folders: []).count == projects.count, "no folders should leave only the projects")
        expect(ProjectListEntry.list(projects: [], folders: folders).count == folders.count, "folders should list on their own when no project exists")
    }

    /// Going back from a project's page finds that project's row: its place in the order, never a folder, and nothing for a
    /// project the list no longer shows.
    private static func projectRowIsFoundInTheListOrder() {
        let entries = ProjectListEntry.list(projects: projects, folders: folders)
        expect(ProjectListEntry.index(ofProject: "repo-b", in: entries) == 1, "beta's row should sit at its place in the order")
        expect(ProjectListEntry.index(ofProject: "repo-c", in: entries) == 2, "gamma's row should sit at its place in the order")
        expect(ProjectListEntry.index(ofProject: "/Users/dev/scratch", in: entries) == nil, "a folder's path is not a project, so no row matches it")
        expect(ProjectListEntry.index(ofProject: "repo-missing", in: entries) == nil, "a project the list no longer shows should have no row")
        expect(ProjectListEntry.index(ofProject: "repo-b", in: []) == nil, "an empty list should have no row")
    }

    private static func folderRowAddsWithItsPathFilled() {
        let entry = ProjectListEntry.folder(folders[0])
        let draft = entry.addDraft
        expect(draft.target == .add, "editing a folder row should open Add Project")
        expect(draft.path == "/Users/dev/scratch", "the folder's path should fill in the path field")
        expect(draft.defaultName == "scratch", "the folder's name should be the name field's placeholder")
        expect(draft.name.isEmpty && draft.color.isEmpty, "the name and colour should start empty")
        do {
            let request = try entry.addDraft.saveRequest()
            expect(request?.method == "project.add" && request?.data["path"] == "/Users/dev/scratch", "saving should add the folder's path")
            expect(request?.data["name"] == nil, "an empty name should be left out, so the project takes the folder's name")
        } catch {
            fail("folder add request threw: \(error)")
        }
        expect(ProjectListEntry.project(projects[0]).addDraft.path.isEmpty, "the add key on a project row should open a blank Add Project")
    }

    private static func folderSessionLabelCountsSessions() {
        expect(TrackerUnlistedFolder(path: "/opt/notes", sessionCount: 1).sessionLabel == "1 session", "one session should read singular")
        expect(folders[0].sessionLabel == "2 sessions", "several sessions should read plural")
    }

    private static func folderRowsDimUntilHighlighted() {
        expect(RowLook.folder(highlighted: false) == .folderRest, "a resting folder row should take the dimmed look")
        expect(RowLook.folderRest.text == .textMeta && RowLook.folderRest.fill == nil, "a folder row's text should be meta, with no fill")
        expect(RowLook.folder(highlighted: true) == .projectCursor, "the highlighted folder row should take the project cursor")
    }

    private static func projectRowsKeepTheirCursorLook() {
        expect(RowLook.project(highlighted: false) == .projectRest, "a resting project row should take the resting interaction look")
        expect(RowLook.project(highlighted: true) == .projectCursor, "the highlighted project row should take the cursor look")
        expect(RowLook.projectCursor.outline == .controlBorder && RowLook.projectCursor.fill == .item, "the cursor look should be filled and outlined in controlBorder")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("ProjectSettingsTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
