import Foundation
import QuestmasterCore
import Testing

struct AgentAvailabilityTests {
    private static func availability() throws -> AgentAvailability {
        let json = """
        {"agents": [
            {"name": "codex", "enabled": true, "defaults": {}},
            {"name": "helper", "enabled": true, "defaults": {}, "worker_only": true},
            {"name": "pi", "enabled": false, "defaults": {}, "worker_only": false}
        ]}
        """
        return try JSONDecoder().decode(AgentAvailability.self, from: Data(json.utf8))
    }

    @Test static func workerOnlyDecodesAndDefaultsToFalse() throws {
        let decoded = try availability()
        expect(decoded.agents.map(\.workerOnly) == [false, true, false], "worker_only should decode, and be false when omitted")
    }

    @Test static func masterNamesLeaveOutDisabledAndWorkerOnlyAgents() throws {
        let decoded = try availability()
        expect(decoded.masterNames == ["codex"], "got \(decoded.masterNames)")
        expect(decoded.enabledNames == ["codex", "helper"], "a worker-only agent is still enabled")
    }

    @Test static func updatesKeepTheRestOfTheEntry() throws {
        let value = AgentAvailability.RoleDefault(model: "example-model", reasoningEffort: "high")
        let updated = try #require(try availability().updatingDefault(value, role: "worker", for: "helper")?.updatingEnabled(false, for: "helper"))
        let helper = try updated.agents.at(1)
        expect(helper.workerOnly && !helper.enabled && helper.defaults == ["worker": value], "got \(helper)")
        expect(updated.updatingEnabled(true, for: "unknown") == nil, "an unknown agent changes nothing")
    }

    @Test static func newSessionOffersNoWorkerOnlyAgent() throws {
        var model = NewSessionFormModel(initialPath: "/tmp/project", agents: [], agentPickerState: .loading)
        model.setAgentAvailability(try availability())
        expect(model.agents == ["codex"] && model.selectedAgent == "codex", "got \(model.agents)")

        model.setAgentAvailability(AgentAvailability(agents: [.init(name: "helper", enabled: true, workerOnly: true)]))
        expect(model.agents.isEmpty && !model.canSubmit, "with only worker-only agents there is no master to start")
    }

    @Test static func theEmptyPickerSaysWhetherAnEnabledAgentCannotRunAMaster() {
        let noneEnabled = "No agents are enabled. Enable one in Settings."
        let noneForMaster = "No enabled agent can run a master. Enable one in Settings."
        let workerOnly = AgentAvailability(agents: [.init(name: "helper", enabled: true, workerOnly: true)])
        var model = NewSessionFormModel(initialPath: "/tmp/project", agents: [], agentPickerState: .loading)

        model.setAgentAvailability(workerOnly)
        expect(model.noAgentsNotice == noneForMaster, "got \(model.noAgentsNotice)")

        model.setAgentAvailability(AgentAvailability(agents: [
            .init(name: "codex", enabled: false),
            .init(name: "helper", enabled: false, workerOnly: true),
        ]))
        expect(model.noAgentsNotice == noneEnabled, "a disabled worker-only agent is not an enabled one, got \(model.noAgentsNotice)")

        model.setAgentAvailability(workerOnly)
        model.beginAgentAvailabilityLoad()
        model.setEnabledAgents([])
        expect(model.noAgentsNotice == noneEnabled, "a new load forgets the last reply, got \(model.noAgentsNotice)")
    }

    @Test static func aWorkerOnlyAgentHasNoMasterDefaults() {
        var model = RoleDefaultsSettingsModel(agents: ["codex", "helper"])
        model.selectTab(1)
        expect(model.selectedRoles == ["master", "worker"], "both roles until the daemon says otherwise")

        expect(model.reconcileAgents(["codex", "helper"], workerOnly: ["helper"]), "the flag alone changes the rows")
        expect(model.rows.map { "\($0.agent):\($0.role)" } == ["codex:master", "codex:worker", "helper:worker"], "got \(model.rows)")
        expect(model.selectedAgent == "helper" && model.selectedRoles == ["worker"] && model.focusedRole == "worker", "the tab keeps only its worker role")
        model.moveFocus(1)
        model.moveFocus(1)
        expect(model.focusedRole == "worker" && model.focusedField == .model, "focus wraps within the worker's two fields")

        expect(!model.reconcileAgents(["codex", "helper"], workerOnly: ["helper"]), "an unchanged reply changes nothing")
        model.selectTab(0)
        expect(model.selectedRoles == ["master", "worker"] && model.focusedRole == "master", "other agents keep both roles")
    }

    @Test static func reconcilingKeepsAWorkerFocusWhenTheMasterRowGoes() {
        var model = RoleDefaultsSettingsModel(agents: ["helper"])
        model.moveFocus(2)
        expect(model.focusedRole == "worker", "sanity")
        model.reconcileAgents(["helper"], workerOnly: ["helper"])
        expect(model.focusedRole == "worker" && model.focusedRowIndex == 0, "got \(model.focusedRole)")
    }
}
