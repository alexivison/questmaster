import Foundation
import QuestmasterCore

struct DestructiveConfirmationTests {
    static func run() {
        deleteSessionCopyIsExplicit()
        deleteArtifactRemovesFileAndLinks()
        deleteArtifactsRemoveFilesAndLinks()
        deleteQuestsCopyIsExplicit()
        deleteProjectNamesItAndSaysWhatIsKept()
        print("DestructiveConfirmationTests: all tests passed")
    }

    private static func deleteProjectNamesItAndSaysWhatIsKept() {
        let spec = DestructiveConfirmation.deleteProject(name: " Questmaster ", projectID: " /tmp/example-app/.git ")
        expect(spec.action == .deleteProject, "project delete action mismatch")
        expect(spec.subjectID == "/tmp/example-app/.git", "project delete subject should be the trimmed project ID")
        expect(spec.title == "Delete project Questmaster?", "project delete title mismatch: \(spec.title)")
        expect(spec.message.contains("Its sessions, quests, artifacts and instructions are kept."), "project delete should say what is kept")
        expect(spec.message.contains("Adding the folder again shows the project."), "project delete should say how to bring it back")
        expect(spec.confirmLabel == "Delete" && spec.cancelLabel == "Cancel", "project delete labels mismatch")
    }

    private static func deleteSessionCopyIsExplicit() {
        let spec = DestructiveConfirmation.deleteSession(sessionID: " qm-worker ")
        expect(spec.action == .deleteSession, "action mismatch")
        expect(spec.subjectID == "qm-worker", "subject should be trimmed")
        expect(spec.title == "Delete session qm-worker?", "title mismatch: \(spec.title)")
        expect(spec.message == "qm-worker will be lost to the void. This can't be undone.", "message mismatch: \(spec.message)")
        expect(spec.confirmLabel == "Banish", "confirm label mismatch")
    }

    private static func deleteArtifactRemovesFileAndLinks() {
        let spec = DestructiveConfirmation.deleteArtifact(ArtifactReference(
            kind: "html",
            path: "/tmp/plan.html",
            label: " Plan ",
            sessionID: "qm-worker",
            addedAt: ""
        ))
        expect(spec.action == .deleteArtifact, "action mismatch")
        expect(spec.subjectID == "/tmp/plan.html", "artifact path mismatch")
        expect(spec.title == "Delete artifact Plan?", "title mismatch: \(spec.title)")
        expect(spec.message.contains("/tmp/plan.html"), "confirmation should show the file path")
        expect(spec.message.contains("every session"), "confirmation should explain shared deletion")
        expect(spec.confirmLabel == "Delete", "confirm label mismatch")
    }

    private static func deleteArtifactsRemoveFilesAndLinks() {
        let paths = ["/tmp/plan.html", "/tmp/diagram.png"]
        let spec = DestructiveConfirmation.deleteArtifacts(paths.map {
            ArtifactReference(kind: "html", path: $0, label: "", addedAt: "")
        })
        expect(spec.action == .deleteArtifacts, "action mismatch")
        expect(spec.title == "Delete 2 artifacts?", "title mismatch: \(spec.title)")
        for path in paths {
            expect(spec.message.contains(path), "confirmation should show selected path \(path)")
        }
        expect(spec.message.contains("every session"), "confirmation should explain shared deletion")
        expect(spec.confirmLabel == "Delete", "confirm label mismatch")
    }

    private static func deleteQuestsCopyIsExplicit() {
        let spec = DestructiveConfirmation.deleteQuests(count: 2)
        expect(spec.action == .deleteQuests, "action mismatch")
        expect(spec.title == "Delete 2 quests?", "title mismatch: \(spec.title)")
        expect(spec.message == "This can't be undone.", "message mismatch: \(spec.message)")
        expect(spec.confirmLabel == "Delete", "confirm label mismatch")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("DestructiveConfirmationTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
