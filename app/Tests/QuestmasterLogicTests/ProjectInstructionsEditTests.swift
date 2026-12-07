import Foundation
import QuestmasterCore

struct ProjectInstructionsEditTests {
    private static let alphaID = "/tmp/alpha/.git"
    private static let betaID = "/tmp/beta/.git"

    static func run() {
        instructionsEditEncodesAudienceProjectAndSession()
        instructionsEditRequiresAudienceProjectAndSession()
        availableForAnAttachedMasterInTheProject()
        availableForAnAttachedWorkerInTheProject()
        availableForAnAttachedPlainShell()
        attachedSessionIDIsTrimmed()
        noProjectBlocksTheAction()
        noAttachedSessionBlocksTheAction()
        panesAreNotQuestmasterSessions()
        sessionMissingFromTheTrackerIsNotAttached()
        sessionInAnotherProjectIsAvailable()
        ungroupedSessionIsAvailable()
        onlyAnAvailableActionIsAvailable()
        print("ProjectInstructionsEditTests: all tests passed")
    }

    private static func instructionsEditEncodesAudienceProjectAndSession() {
        do {
            let request = try ServeMutationRequests.instructionsEdit(audience: " shared ", projectID: " /tmp/alpha/.git ", sessionID: " qm-demo ")
            let object = request.jsonObject(id: "instructions-edit") as NSDictionary
            let data = object["data"] as? NSDictionary
            expect(object["method"] as? String == "instructions.edit", "instructions edit should send the instructions.edit method")
            expect(data?["audience"] as? String == "shared", "instructions edit audience should be trimmed")
            expect(data?["project_id"] as? String == "/tmp/alpha/.git", "instructions edit project ID should be trimmed and passed through")
            expect(data?["session_id"] as? String == "qm-demo", "instructions edit session ID should be trimmed")
            expect(data?.count == 3, "instructions edit should send only audience, project_id and session_id")
        } catch {
            fail("instructions edit request threw \(error)")
        }
    }

    private static func instructionsEditRequiresAudienceProjectAndSession() {
        do {
            _ = try ServeMutationRequests.instructionsEdit(audience: "shared", projectID: "  ", sessionID: "qm-demo")
            fail("a blank project ID should be refused")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("project_id"), "a blank project ID should name project_id, got \(error)")
        } catch {
            fail("a blank project ID threw the wrong error \(error)")
        }
        do {
            _ = try ServeMutationRequests.instructionsEdit(audience: "shared", projectID: alphaID, sessionID: "")
            fail("a blank session ID should be refused")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("session_id"), "a blank session ID should name session_id, got \(error)")
        } catch {
            fail("a blank session ID threw the wrong error \(error)")
        }
    }

    private static func availableForAnAttachedMasterInTheProject() {
        expect(decide() == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-master")),
               "a master attached in the selected project should open its instructions")
        expect(decide().isAvailable, "an available action should report itself available")
    }

    private static func availableForAnAttachedWorkerInTheProject() {
        let worker = session(id: "qm-worker", role: "worker", project: alphaID, parentID: "qm-master")
        expect(decide(attached: "qm-worker", sessions: [worker]) == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-worker")),
               "a worker attached in the selected project should open its instructions")
    }

    private static func availableForAnAttachedPlainShell() {
        let shell = session(id: "qm-shell", role: "shell", project: alphaID)
        expect(decide(attached: "qm-shell", sessions: [shell]) == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-shell")),
               "a plain shell attached in the selected project should open its instructions")
    }

    private static func attachedSessionIDIsTrimmed() {
        expect(decide(attached: " qm-master\n") == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-master")),
               "the attached session ID should be trimmed before it is matched")
    }

    private static func noProjectBlocksTheAction() {
        expect(decide(projectID: nil) == .unavailable(.noProject), "a folder or empty highlight should block the action")
        expect(decide(projectID: "  ") == .unavailable(.noProject), "a blank selected project should count as none")
    }

    private static func noAttachedSessionBlocksTheAction() {
        expect(decide(attached: nil) == .unavailable(.noAttachedSession), "no attached session should block the action")
        expect(decide(attached: " ") == .unavailable(.noAttachedSession), "a blank attached session should count as none")
    }

    private static func panesAreNotQuestmasterSessions() {
        for role in ["tmux", "orphan"] {
            let pane = session(id: "qm-pane", role: role, project: alphaID)
            expect(decide(attached: "qm-pane", sessions: [pane]) == .unavailable(.noAttachedSession),
                   "a \(role) pane is not a Questmaster session, so it should not open its instructions")
        }
    }

    private static func sessionMissingFromTheTrackerIsNotAttached() {
        expect(decide(attached: "qm-gone") == .unavailable(.noAttachedSession),
               "an attached session the tracker does not list should not open its instructions")
    }

    private static func sessionInAnotherProjectIsAvailable() {
        let other = session(id: "qm-master", role: "master", project: betaID)
        expect(decide(sessions: [other]) == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-master")),
               "a session in another project should open the selected project's instructions")
    }

    private static func ungroupedSessionIsAvailable() {
        let ungrouped = session(id: "qm-shell", role: "shell", project: "")
        expect(decide(attached: "qm-shell", sessions: [ungrouped]) == .available(ProjectInstructionsEditTarget(projectID: alphaID, sessionID: "qm-shell")),
               "a session outside any repo should open the selected project's instructions")
    }

    private static func onlyAnAvailableActionIsAvailable() {
        expect(!decide(projectID: nil).isAvailable, "a blocked action should not report itself available")
        expect(!decide(attached: nil).isAvailable, "a session-less action should not report itself available")
    }

    /// The selected project, the attached session and the tracker's sessions; each default is the case that opens.
    private static func decide(
        projectID: String? = alphaID,
        attached: String? = "qm-master",
        sessions: [TrackerSession]? = nil
    ) -> ProjectInstructionsEditAvailability {
        ProjectInstructionsEdit.availability(
            projectID: projectID,
            attachedSessionID: attached,
            sessions: sessions ?? [session(id: "qm-master", role: "master", project: alphaID)]
        )
    }

    private static func session(id: String, role: String, project: String, parentID: String = "") -> TrackerSession {
        TrackerSession(id: id, title: id, repoIdentity: project, repoName: "alpha", role: role, parentID: parentID)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("ProjectInstructionsEditTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
