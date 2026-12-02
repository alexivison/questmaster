import Foundation
import QuestmasterCore

struct SettingsSidebarTests {
    static func run() {
        sidebarListsProjectsUnderProjectsInUserOrder()
        sidebarWithoutProjectsHasNoProjectPages()
        stepWrapsAtBothEnds()
        stepMovesThroughProjectPages()
        unlistedPageStepsFromTheFirstPage()
        print("SettingsSidebarTests: all tests passed")
    }

    private static func sidebarListsProjectsUnderProjectsInUserOrder() {
        let sections = SettingsSidebar.sections(projectIDs: ["repo-b", "repo-a"])
        expect(sections == [.modelsAndReasoning, .projects, .project("repo-b"), .project("repo-a"), .memory, .tracker, .watcher, .tmux],
               "each project should sit under Projects in the user's order, with Memory after them, got \(sections)")
    }

    private static func sidebarWithoutProjectsHasNoProjectPages() {
        expect(SettingsSidebar.sections(projectIDs: []) == [.modelsAndReasoning, .projects, .memory, .tracker, .watcher, .tmux],
               "with no projects the sidebar should have no project pages")
    }

    private static func stepWrapsAtBothEnds() {
        let ids = ["repo-a"]
        expect(SettingsSidebar.step(from: .tmux, by: 1, projectIDs: ids) == .modelsAndReasoning,
               "J from the last page should wrap to the first")
        expect(SettingsSidebar.step(from: .modelsAndReasoning, by: -1, projectIDs: ids) == .tmux,
               "K from the first page should wrap to the last")
    }

    private static func stepMovesThroughProjectPages() {
        let ids = ["repo-a", "repo-b"]
        expect(SettingsSidebar.step(from: .projects, by: 1, projectIDs: ids) == .project("repo-a"),
               "J from Projects should reach the first project's page")
        expect(SettingsSidebar.step(from: .project("repo-a"), by: 1, projectIDs: ids) == .project("repo-b"),
               "J should step from one project's page to the next")
        expect(SettingsSidebar.step(from: .project("repo-b"), by: 1, projectIDs: ids) == .memory,
               "J past the last project should reach Memory")
        expect(SettingsSidebar.step(from: .memory, by: -1, projectIDs: ids) == .project("repo-b"),
               "K from Memory should reach the last project's page")
    }

    /// A page the sidebar no longer lists, such as a removed project's, steps from the first page.
    private static func unlistedPageStepsFromTheFirstPage() {
        let ids = ["repo-a"]
        expect(SettingsSidebar.step(from: .project("repo-gone"), by: 1, projectIDs: ids) == .projects,
               "a removed project's page should step down from the first page")
        expect(SettingsSidebar.step(from: .project("repo-gone"), by: -1, projectIDs: ids) == .tmux,
               "a removed project's page should step up from the first page, wrapping to the last")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("SettingsSidebarTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
