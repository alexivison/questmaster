import Foundation
import QuestmasterCore
import Testing

struct TmuxSettingsModelTests {
    @Test static func settingsFollowTheDaemonsStatus() throws {
        let status = try TmuxConfigStatus.decodeResponse(TestFiles.contractFixture("tmux_config_response_envelope.json"))
        expect(status.config == "/tmp/example/tmux/questmaster.conf", "config path should come from the daemon")
        expect(status.enforced == "/tmp/example/tmux/enforced.questmaster.conf", "enforced path should match the label")
        expect(status.effectiveLabel == "questmaster", "effective label should come from the daemon")
        var model = TmuxSettingsModel(status: status)
        expect(model.canReload, "a running server can reload")
        expect(!model.canRestart && model.restartCaption.contains("1 session"), "sessions should block restart with a reason")
        expect(model.focusedAction == .restart, "the page opens on its top action, Restart, even while sessions block it")
        model.moveFocus(1)
        expect(model.focusedAction == .openEditor, "j should move to the next action")
        model.moveFocus(-1)
        expect(model.focusedAction == .restart, "k should move to the previous action")
        expect(model.showsEditedSinceStart, "edited flag should follow status")
        expect(!model.showsEnforcedPending, "pending flag should follow status")

        var empty = status
        empty.sessions = 0
        empty.enforcedPending = true
        empty.builtinTemplateVersion = empty.templateVersion + 1
        model = TmuxSettingsModel(status: empty)
        expect(model.canRestart, "a running empty server can restart")
        expect(model.statusTitle == "Running" && model.statusDetail.contains("0 sessions"), "a running server says since when and how many sessions")
        expect(model.focusedAction == .restart, "the page leads with Restart")
        expect(TmuxSettingsAction.allCases == [.restart, .openEditor, .reveal, .check, .reload], "the actions follow the page's order: Server, then Config")
        expect(model.showsEnforcedPending, "pending flag should follow status")
        expect(model.showsNewerTemplate, "a newer built-in template should be announced")

        var stopped = empty
        stopped.running = false
        model = TmuxSettingsModel(status: stopped)
        expect(!model.canReload && !model.canRestart, "a stopped server has no live actions")
        expect(model.statusTitle == "Not running" && model.statusDetail.contains("next session start"), "stopped state should explain when config loads")
        expect(model.restartCaption.contains("not running"), "restart should explain why it is disabled")

        let checked = try TmuxConfigCheck.decodeResponse(TestFiles.contractFixture("tmux_config_check_response_envelope.json"))
        expect(checked.ok && checked.errors.isEmpty, "successful check should decode")
        let reloaded = try TmuxConfigReload.decodeResponse(TestFiles.contractFixture("tmux_config_reload_response_envelope.json"))
        expect(reloaded.running && reloaded.errors.isEmpty, "reload fixture should decode")
        let restarted = try TmuxServerRestart.decodeResponse(TestFiles.contractFixture("tmux_server_restart_response_envelope.json"))
        expect(restarted.refused && restarted.sessions == 1, "restart refusal should decode")
        let failed = try TmuxConfigCheck.decodeResponse(Data(#"{"protocol_version":4,"type":"response","ok":true,"topic":"tmux.config.check","data":{"ok":false,"errors":["/tmp/example.conf:7: unknown option"],"effective_label":"questmaster"}}"#.utf8))
        expect(!failed.ok && failed.errors == ["/tmp/example.conf:7: unknown option"], "file and line errors should survive decoding")
        expect((try? TmuxConfigStatus.decodeResponse(Data(#"{"data":{"running":"yes"}}"#.utf8))) == nil, "invalid status should fail decoding")
        expect((try? TmuxConfigCheck.decodeResponse(Data(#"{"data":{"ok":false,"errors":"bad"}}"#.utf8))) == nil, "invalid check should fail decoding")
    }
}
