import Foundation
import QuestmasterCore

struct MemorySettingsTests {
    private static let alpha = TrackerProject(id: "repo-a", name: "alpha")
    private static let beta = TrackerProject(id: "repo-b", name: "beta", memoryDisabled: true)
    private static let gamma = TrackerProject(id: "repo-c", name: "gamma")
    private static let projects = [alpha, beta, gamma]

    static func run() {
        listsSplitByEachProjectsSwitchInUserOrder()
        rowsStartWithTheGlobalSwitchThenDisabledThenEnabled()
        projectMoveSendsTheOppositeList()
        projectMoveIsNilWhenTheListsAreInactive()
        projectMoveIsNilWhenTheProjectIsUnlistedOrAlreadyThere()
        toggleFlipsTheGlobalSwitch()
        toggleMovesTheRowsProject()
        arrowMovesAProjectToTheListItNames()
        projectSwitchFlipsItsOwnState()
        projectMemoryEnableRequiresTheProject()
        trackerDecodesMemoryDisabled()
        print("MemorySettingsTests: all tests passed")
    }

    private static func listsSplitByEachProjectsSwitchInUserOrder() {
        let lists = MemoryProjectLists(projects: projects)
        expect(lists.enabled.map(\.id) == ["repo-a", "repo-c"], "the Enabled list should hold the projects whose switch is on, in the user's order")
        expect(lists.disabled.map(\.id) == ["repo-b"], "the Disabled list should hold the projects whose switch is off")
    }

    private static func rowsStartWithTheGlobalSwitchThenDisabledThenEnabled() {
        let rows = MemoryProjectLists(projects: projects).rows
        expect(rows == [.globalSwitch, .project("repo-b"), .project("repo-a"), .project("repo-c")],
               "the rows should run the global switch, then Disabled, then Enabled, got \(rows)")
    }

    private static func projectMoveSendsTheOppositeList() {
        do {
            guard let request = try MemorySettings.projectMove(projectID: "repo-a", toEnabled: false, in: projects, globalDisabled: false) else {
                fail("moving an Enabled project to Disabled should send a request")
            }
            let sent = wire(request)
            expect(sent.method == "project.memory.enable", "a move should send project.memory.enable")
            expect(sent.data?["project_id"] as? String == "repo-a", "a move should name the project")
            expect(sent.data?["enabled"] as? Bool == false, "a move to Disabled should send enabled false")
        } catch {
            fail("a move threw \(error)")
        }
    }

    private static func projectMoveIsNilWhenTheListsAreInactive() {
        do {
            let move = try MemorySettings.projectMove(projectID: "repo-a", toEnabled: false, in: projects, globalDisabled: true)
            expect(move == nil, "the lists are inactive while the global switch is off, so a move should send nothing")
        } catch {
            fail("a move with the lists inactive threw \(error)")
        }
    }

    private static func projectMoveIsNilWhenTheProjectIsUnlistedOrAlreadyThere() {
        do {
            let already = try MemorySettings.projectMove(projectID: "repo-b", toEnabled: false, in: projects, globalDisabled: false)
            expect(already == nil, "a project already on the Disabled list should not be sent there again")
            let unlisted = try MemorySettings.projectMove(projectID: "repo-missing", toEnabled: true, in: projects, globalDisabled: false)
            expect(unlisted == nil, "a project the tracker does not list should send nothing")
        } catch {
            fail("a move that should send nothing threw \(error)")
        }
    }

    private static func toggleFlipsTheGlobalSwitch() {
        let enable = wire(MemorySettings.globalSwitchRequest(memoryDisabled: true))
        expect(enable.method == "memory.enable", "the global switch should send memory.enable")
        expect(enable.data?["enabled"] as? Bool == true, "turning memory on from off should send enabled true")
        let disable = wire(MemorySettings.globalSwitchRequest(memoryDisabled: false))
        expect(disable.data?["enabled"] as? Bool == false, "turning memory off from on should send enabled false")
        do {
            guard let toggled = try MemorySettings.toggleRequest(on: .globalSwitch, in: projects, globalDisabled: true) else {
                fail("Return on the global switch should send a request")
            }
            expect(wire(toggled).data?["enabled"] as? Bool == true, "Return on a disabled global switch should turn memory on")
        } catch {
            fail("the global toggle threw \(error)")
        }
    }

    private static func toggleMovesTheRowsProject() {
        do {
            guard let enabling = try MemorySettings.toggleRequest(on: .project("repo-b"), in: projects, globalDisabled: false) else {
                fail("Return on a Disabled project should move it to Enabled")
            }
            expect(wire(enabling).data?["enabled"] as? Bool == true, "Return on a Disabled project should send enabled true")
            guard let disabling = try MemorySettings.toggleRequest(on: .project("repo-a"), in: projects, globalDisabled: false) else {
                fail("Return on an Enabled project should move it to Disabled")
            }
            expect(wire(disabling).data?["enabled"] as? Bool == false, "Return on an Enabled project should send enabled false")
            let inactive = try MemorySettings.toggleRequest(on: .project("repo-a"), in: projects, globalDisabled: true)
            expect(inactive == nil, "Return on a project should send nothing while the global switch is off")
        } catch {
            fail("a row toggle threw \(error)")
        }
    }

    private static func arrowMovesAProjectToTheListItNames() {
        do {
            guard let toEnabled = try MemorySettings.moveRequest(from: .project("repo-b"), toEnabled: true, in: projects, globalDisabled: false) else {
                fail("→ on a Disabled project should move it to Enabled")
            }
            expect(wire(toEnabled).data?["enabled"] as? Bool == true, "→ should send enabled true")
            guard let toDisabled = try MemorySettings.moveRequest(from: .project("repo-a"), toEnabled: false, in: projects, globalDisabled: false) else {
                fail("← on an Enabled project should move it to Disabled")
            }
            expect(wire(toDisabled).data?["enabled"] as? Bool == false, "← should send enabled false")
            let alreadyEnabled = try MemorySettings.moveRequest(from: .project("repo-a"), toEnabled: true, in: projects, globalDisabled: false)
            expect(alreadyEnabled == nil, "→ on an Enabled project should do nothing")
            let globalRow = try MemorySettings.moveRequest(from: .globalSwitch, toEnabled: false, in: projects, globalDisabled: false)
            expect(globalRow == nil, "← on the global switch should take no move")
        } catch {
            fail("an arrow move threw \(error)")
        }
    }

    private static func projectSwitchFlipsItsOwnState() {
        do {
            let turningOff = try MemorySettings.projectSwitchRequest(project: alpha)
            expect(wire(turningOff).data?["enabled"] as? Bool == false, "an Enabled project's switch should send enabled false")
            let turningOn = try MemorySettings.projectSwitchRequest(project: beta)
            expect(wire(turningOn).data?["enabled"] as? Bool == true, "a Disabled project's switch should send enabled true")
        } catch {
            fail("a project switch threw \(error)")
        }
    }

    private static func projectMemoryEnableRequiresTheProject() {
        do {
            _ = try ServeMutationRequests.projectMemoryEnable(projectID: "  ", enabled: true)
            fail("a blank project ID should be refused")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("project_id"), "a blank project ID should name project_id, got \(error)")
        } catch {
            fail("a blank project ID threw the wrong error \(error)")
        }
    }

    private static func trackerDecodesMemoryDisabled() {
        do {
            let decoder = JSONDecoder()
            let disabled = try decoder.decode(TrackerSnapshot.self, from: Data(#"{"memory_disabled":true}"#.utf8))
            expect(disabled.memoryDisabled, "a tracker with memory_disabled true should decode as memory off")
            let absent = try decoder.decode(TrackerSnapshot.self, from: Data("{}".utf8))
            expect(!absent.memoryDisabled, "a tracker without memory_disabled should mean memory is on")
            let disabledProject = try decoder.decode(TrackerProject.self, from: Data(#"{"id":"repo-b","name":"beta","memory_disabled":true}"#.utf8))
            expect(disabledProject.memoryDisabled, "a project with memory_disabled true should decode as memory off")
            let enabledProject = try decoder.decode(TrackerProject.self, from: Data(#"{"id":"repo-a","name":"alpha"}"#.utf8))
            expect(!enabledProject.memoryDisabled, "a project without memory_disabled should mean memory is on")
        } catch {
            fail("the tracker failed to decode memory_disabled: \(error)")
        }
    }

    /// The method and data a request sends, for checking the wire values.
    private static func wire(_ request: ServeMutationRequest) -> (method: String?, data: NSDictionary?) {
        let object = request.jsonObject(id: "memory-settings") as NSDictionary
        return (object["method"] as? String, object["data"] as? NSDictionary)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("MemorySettingsTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
