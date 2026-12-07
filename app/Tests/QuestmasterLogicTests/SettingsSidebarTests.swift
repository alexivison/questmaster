import Foundation
import QuestmasterCore

struct SettingsSidebarTests {
    static func run() {
        sidebarListsNoProjects()
        stepWrapsAtBothEnds()
        stepFromAProjectPageStepsFromProjects()
        projectPageIsUnderProjectsInTheSidebar()
        print("SettingsSidebarTests: all tests passed")
    }

    /// Projects is the one entry for projects: the sidebar has no project pages of its own, so no project ID is listed.
    private static func sidebarListsNoProjects() {
        expect(SettingsSidebar.pages == [.agents, .instructions, .projects, .display, .tmux],
               "the sidebar should list only its own pages, got \(SettingsSidebar.pages)")
        expect(SettingsSidebar.groups.map(\.title) == ["Sessions", "Workspace", "Appearance", "System"],
               "the sidebar's groups should be Sessions, Workspace, Appearance and System")
        expect(SettingsSidebar.groups.first?.pages == [.agents, .instructions], "Sessions holds Agents and Instructions")
    }

    private static func stepWrapsAtBothEnds() {
        expect(SettingsSidebar.step(from: .tmux, by: 1) == .agents,
               "J from the last page should wrap to the first")
        expect(SettingsSidebar.step(from: .agents, by: -1) == .tmux,
               "K from the first page should wrap to the last")
        expect(SettingsSidebar.step(from: .agents, by: 1) == .instructions, "J from Agents should reach Instructions")
        expect(SettingsSidebar.step(from: .instructions, by: 1) == .projects, "J from Instructions should reach Projects")
        expect(SettingsSidebar.step(from: .projects, by: 1) == .display, "J from Projects should reach Display")
        expect(SettingsSidebar.step(from: .display, by: 1) == .tmux, "J from Display should reach Tmux")
        expect(SettingsSidebar.step(from: .tmux, by: -1) == .display, "K from Tmux should reach Display")
        expect(SettingsSidebar.step(from: .projects, by: -1) == .instructions, "K from Projects should reach Instructions")
    }

    /// A project's page is not an entry of its own, so K and J from it step as they do from Projects.
    private static func stepFromAProjectPageStepsFromProjects() {
        expect(SettingsSidebar.step(from: .project("repo-a"), by: 1) == .display,
               "J from a project's page should step past Projects to Display")
        expect(SettingsSidebar.step(from: .project("repo-a"), by: -1) == .instructions,
               "K from a project's page should step before Projects to Instructions")
        expect(SettingsSidebar.step(from: .project("repo-gone"), by: 1) == .display,
               "a project's page steps from Projects whether or not the project is still listed")
    }

    /// The sidebar keeps Projects selected while a project's page is open.
    private static func projectPageIsUnderProjectsInTheSidebar() {
        expect(SettingsSection.project("repo-a").sidebarPage == .projects, "a project's page should sit under Projects")
        expect(SettingsSection.projects.sidebarPage == .projects, "Projects should be its own entry")
        expect(SettingsSection.display.sidebarPage == .display, "a top-level page should be its own entry")
        expect(SettingsSection.instructions.sidebarPage == .instructions, "Instructions should be its own entry")
        expect(SettingsSection.instructions.parentPage == nil, "Instructions is a top-level page, so Esc closes Settings from it")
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
