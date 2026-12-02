import Foundation
import QuestmasterCore

struct ProjectMemoryEditTests {
    private static let alphaID = "/tmp/alpha/.git"

    static func run() {
        memoryEditEncodesProjectAndSession()
        memoryEditRequiresProjectAndSession()
        availableForAnAttachedMasterInTheProject()
        availableForAnAttachedWorkerInTheProject()
        attachedSessionIDIsTrimmed()
        arrangingBlocksTheAction()
        arrangingComesFirst()
        noProjectBlocksTheAction()
        noAttachedSessionBlocksTheAction()
        plainShellsAndPanesAreNotManaged()
        sessionMissingFromTheTrackerIsNotManaged()
        sessionInAnotherProjectBlocksTheAction()
        ungroupedSessionIsNotInTheProject()
        onlyAnAvailableActionIsAvailable()
        print("ProjectMemoryEditTests: all tests passed")
    }

    private static func memoryEditEncodesProjectAndSession() {
        do {
            let request = try ServeMutationRequests.projectMemoryEdit(projectID: " /tmp/alpha/.git ", sessionID: " qm-demo ")
            let object = request.jsonObject(id: "project-memory-edit") as NSDictionary
            let data = object["data"] as? NSDictionary
            expect(object["method"] as? String == "project.memory.edit", "memory edit should send the project.memory.edit method")
            expect(data?["project_id"] as? String == "/tmp/alpha/.git", "memory edit project ID should be trimmed and passed through")
            expect(data?["session_id"] as? String == "qm-demo", "memory edit session ID should be trimmed")
            expect(data?.count == 2, "memory edit should send only project_id and session_id")
        } catch {
            fail("memory edit request threw \(error)")
        }
    }

    private static func memoryEditRequiresProjectAndSession() {
        do {
            _ = try ServeMutationRequests.projectMemoryEdit(projectID: "  ", sessionID: "qm-demo")
            fail("a blank project ID should be refused")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("project_id"), "a blank project ID should name project_id, got \(error)")
        } catch {
            fail("a blank project ID threw the wrong error \(error)")
        }
        do {
            _ = try ServeMutationRequests.projectMemoryEdit(projectID: alphaID, sessionID: "")
            fail("a blank session ID should be refused")
        } catch let error as ServeMutationRequestError {
            expect(error == .missing("session_id"), "a blank session ID should name session_id, got \(error)")
        } catch {
            fail("a blank session ID threw the wrong error \(error)")
        }
    }

    private static func availableForAnAttachedMasterInTheProject() {
        expect(decide() == .available(ProjectMemoryEditTarget(projectID: alphaID, sessionID: "qm-master")),
               "a managed master attached in the highlighted project should open its note")
        expect(decide().isAvailable, "an available action should report itself available")
    }

    private static func availableForAnAttachedWorkerInTheProject() {
        let worker = session(id: "qm-worker", role: "worker", project: alphaID, parentID: "qm-master")
        expect(decide(attached: "qm-worker", sessions: [worker]) == .available(ProjectMemoryEditTarget(projectID: alphaID, sessionID: "qm-worker")),
               "a worker attached in the highlighted project is a managed session")
    }

    private static func attachedSessionIDIsTrimmed() {
        expect(decide(attached: " qm-master\n") == .available(ProjectMemoryEditTarget(projectID: alphaID, sessionID: "qm-master")),
               "the attached session ID should be trimmed before it is matched")
    }

    private static func arrangingBlocksTheAction() {
        expect(decide(isArranging: true) == .unavailable(.arranging), "arranging should block the note")
        expect(!decide(isArranging: true).isAvailable, "arranging should leave the action unavailable")
    }

    /// The first block that applies wins: an arranging list reports arranging even with no project highlighted.
    private static func arrangingComesFirst() {
        expect(decide(projectID: nil, isArranging: true) == .unavailable(.arranging),
               "arranging should be reported before a missing project")
    }

    private static func noProjectBlocksTheAction() {
        expect(decide(projectID: nil) == .unavailable(.noProject), "a folder or empty highlight should block the note")
        expect(decide(projectID: "  ") == .unavailable(.noProject), "a blank highlighted project should count as none")
    }

    private static func noAttachedSessionBlocksTheAction() {
        expect(decide(attached: nil) == .unavailable(.noManagedSession), "no attached session should block the note")
        expect(decide(attached: " ") == .unavailable(.noManagedSession), "a blank attached session should count as none")
    }

    private static func plainShellsAndPanesAreNotManaged() {
        for role in ["shell", "tmux", "orphan"] {
            let pane = session(id: "qm-pane", role: role, project: alphaID)
            expect(decide(attached: "qm-pane", sessions: [pane]) == .unavailable(.noManagedSession),
                   "a \(role) session is not managed, so it should not open the note")
        }
    }

    private static func sessionMissingFromTheTrackerIsNotManaged() {
        expect(decide(attached: "qm-gone") == .unavailable(.noManagedSession),
               "an attached session the tracker does not list should not open the note")
    }

    private static func sessionInAnotherProjectBlocksTheAction() {
        let other = session(id: "qm-master", role: "master", project: "/tmp/beta/.git")
        expect(decide(sessions: [other]) == .unavailable(.otherProject),
               "a managed session in another project should not open this project's note")
        expect(!decide(sessions: [other]).isAvailable, "another project's session should leave the action unavailable")
    }

    private static func ungroupedSessionIsNotInTheProject() {
        let ungrouped = session(id: "qm-master", role: "master", project: "")
        expect(decide(sessions: [ungrouped]) == .unavailable(.otherProject),
               "a managed session outside any repo belongs to no project, so it should not open a project's note")
    }

    private static func onlyAnAvailableActionIsAvailable() {
        expect(!decide(projectID: nil).isAvailable, "a blocked action should not report itself available")
        expect(!decide(attached: nil).isAvailable, "a session-less action should not report itself available")
    }

    /// The highlighted project, the attached session and the tracker's sessions; each default is the case that opens.
    private static func decide(
        projectID: String? = alphaID,
        isArranging: Bool = false,
        attached: String? = "qm-master",
        sessions: [TrackerSession]? = nil
    ) -> ProjectMemoryEditAvailability {
        ProjectMemoryEdit.availability(
            projectID: projectID,
            isArranging: isArranging,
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
        fputs("ProjectMemoryEditTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
