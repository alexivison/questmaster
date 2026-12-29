import Foundation
import QuestmasterCore
import Testing

struct DaemonSettingsModelTests {
    private static func model(_ json: String) throws -> DaemonSettingsModel {
        DaemonSettingsModel(status: try JSONDecoder().decode(DaemonStatus.self, from: Data(json.utf8)))
    }

    @Test static func aFailingHostShowsUnderAHealthyProcess() throws {
        let model = try model("""
        {"running":true,"pid":42,"started_unix":1797548340,"identity":"canonical","jobs":true,"pr_hosts":[
          {"host":"git.example.com","last_success_unix":1798507000},
          {"host":"github.com","last_success_unix":1798500000,"error":"x509: OSStatus -26276","retry_unix":1798507200}]}
        """)
        expect(model.isRunning && model.statusTitle == "Running", "an answering daemon runs")
        expect(model.statusDetail.hasPrefix("canonical \u{00B7} pid 42 \u{00B7} since "), "the detail names the process and its start, got \(model.statusDetail)")
        expect(model.pollingNote == nil, "listed hosts need no note")
        let good = try model.hosts.at(0)
        expect(!good.isFailing && good.detail.hasPrefix("last success ") && !good.detail.contains("next try"), "a working host says when it last worked")
        let failing = try model.hosts.at(1)
        expect(failing.isFailing && failing.error == "x509: OSStatus -26276", "the poll's error reaches the page")
        expect(failing.detail.contains("last success ") && failing.detail.contains("next try "), "a failing host says when it last worked and tries next")
    }

    @Test static func missingFactsAreLeftOut() throws {
        let old = try model(#"{"running":true,"pid":42,"identity":"canonical","jobs":true}"#)
        expect(old.statusDetail == "canonical \u{00B7} pid 42", "a daemon that sends no start time shows none")
        expect(old.pollingNote?.contains("Nothing to poll") == true, "no host is explained")
        let idle = try model(#"{"running":true,"pid":42,"identity":"dev-1","jobs":false}"#)
        expect(idle.pollingNote == "This daemon does not poll pull requests.", "a daemon without the jobs says so")
        let fresh = DaemonPRHost(host: "github.com", error: "refused")
        expect(fresh.detail == "no success since the daemon started or updated", "a host that never worked says so")
    }

    @Test static func anUnreachableDaemonGivesItsReason() {
        let model = DaemonSettingsModel(failure: "backend unavailable")
        expect(!model.isRunning && model.statusTitle == "Not reachable", "a failed call is not a running daemon")
        expect(model.statusDetail == "backend unavailable" && model.pollingNote == nil && model.hosts.isEmpty, "only the reason shows")
    }
}
