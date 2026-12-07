import Foundation
import QuestmasterCore

struct InstructionsSettingsTests {
    static func run() {
        presenceDecodesTheSnapshotShape()
        trackerRowsCarryTheirPresence()
        generalRowsReadCustomDefaultAndEmpty()
        projectRowsReadSetAndEmpty()
        resetAndClearLabelsFollowTheSlot()
        rowsRunSharedMasterWorker()
        revsDecodeTheSnapshotShape()
        stopsMoveBetweenRowsAndKeepThePart()
        stopsShiftAlongTheRowsParts()
        aVanishedPartFallsBackToTheField()
        captionGivesEditsReason()
        print("InstructionsSettingsTests: all tests passed")
    }

    private static func presenceDecodesTheSnapshotShape() {
        let presence = decode(InstructionsPresence.self, #"{"shared": true, "worker": true}"#)
        expect(presence == InstructionsPresence(shared: true, worker: true), "a presence should read the keys it has and default the rest to false")
        expect(decode(InstructionsPresence.self, "{}") == .none, "an empty object should be no files")
    }

    private static func trackerRowsCarryTheirPresence() {
        let snapshot = decode(TrackerSnapshot.self, #"""
        {"projects": [{"id": "/tmp/a/.git", "name": "a", "instructions": {"master": true}}, {"id": "/tmp/b/.git", "name": "b"}],
         "instructions": {"shared": true}}
        """#)
        expect(snapshot.instructions == InstructionsPresence(shared: true), "the top-level instructions should decode as the general slots")
        expect(snapshot.projects[0].instructions == InstructionsPresence(master: true), "a project row should carry its own slots")
        expect(snapshot.projects[1].instructions == .none, "a project with no key has no files")
        expect(decode(TrackerSnapshot.self, "{}").instructions == .none, "an old snapshot has no general files")
    }

    private static func generalRowsReadCustomDefaultAndEmpty() {
        let rows = InstructionsSettings.rows(scope: .general, presence: .none)
        expect(rows.map(\.stateLabel) == ["empty", "default", "default"], "general rows with no file should read empty, default, default, got \(rows.map(\.stateLabel))")
        let custom = InstructionsSettings.rows(scope: .general, presence: InstructionsPresence(shared: true, master: true, worker: true))
        expect(custom.map(\.stateLabel) == ["custom", "custom", "custom"], "general rows with a file should read custom, got \(custom.map(\.stateLabel))")
    }

    private static func projectRowsReadSetAndEmpty() {
        let scope = InstructionsScope.project("/tmp/a/.git")
        let empty = InstructionsSettings.rows(scope: scope, presence: .none)
        expect(empty.map(\.stateLabel) == ["empty"], "a project has one row, empty with no file, got \(empty.map(\.stateLabel))")
        let set = InstructionsSettings.rows(scope: scope, presence: InstructionsPresence(shared: true, master: true))
        expect(set.map(\.stateLabel) == ["set"], "a project's shared file reads set, and no other slot counts, got \(set.map(\.stateLabel))")
        expect(set.map(\.title) == ["Shared"], "a project's row is titled Shared, under its page's Instructions group, got \(set.map(\.title))")
        expect(set[0].description.contains("this project's master and worker sessions"), "the description should name both roles")
    }

    private static func resetAndClearLabelsFollowTheSlot() {
        let general = InstructionsSettings.rows(scope: .general, presence: .none)
        expect(general.map(\.removeLabel) == ["Clear", "Reset", "Reset"], "a general master or worker slot resets to its default; shared clears, got \(general.map(\.removeLabel))")
        let project = InstructionsSettings.rows(scope: .project("/tmp/a/.git"), presence: .none)
        expect(project.map(\.removeLabel) == ["Clear"], "a project slot clears, got \(project.map(\.removeLabel))")
    }

    private static func rowsRunSharedMasterWorker() {
        let rows = InstructionsSettings.rows(scope: .general, presence: .none)
        expect(rows.map(\.title) == ["Shared", "Master", "Worker"], "rows should run Shared, Master, Worker, got \(rows.map(\.title))")
        expect(rows.map(\.audience.rawValue) == ["shared", "master", "worker"], "audiences should carry their wire names")
    }

    private static func revsDecodeTheSnapshotShape() {
        let snapshot = decode(TrackerSnapshot.self, #"""
        {"projects": [{"id": "/tmp/a/.git", "name": "a", "instructions_revs": {"shared": "0123456789abcdef"}}],
         "instructions_revs": {"master": "fedcba9876543210"}}
        """#)
        expect(snapshot.instructionsRevs.rev(.master) == "fedcba9876543210", "the top-level revs should decode by audience")
        expect(snapshot.instructionsRevs.rev(.shared) == "", "an audience with no file has no rev")
        expect(snapshot.projects[0].instructionsRevs.rev(.shared) == "0123456789abcdef", "a project row should carry its shared rev")
        expect(decode(TrackerSnapshot.self, "{}").instructionsRevs == .none, "an old snapshot has no revs")
    }

    private static func stopsMoveBetweenRowsAndKeepThePart() {
        let audiences = InstructionsAudience.allCases
        let parts: (InstructionsAudience) -> [InstructionsPart] = { $0 == .worker ? [.field, .openEditor] : [.field, .remove, .openEditor] }
        let sharedRemove = InstructionsStop(audience: .shared, part: .remove)
        expect(sharedRemove.moved(by: 1, audiences: audiences, parts: parts) == InstructionsStop(audience: .master, part: .remove),
               "j should keep a part the next row has")
        expect(InstructionsStop(audience: .master, part: .remove).moved(by: 1, audiences: audiences, parts: parts) == InstructionsStop(audience: .worker),
               "j should land on the field when the next row lacks the part")
        expect(InstructionsStop.first.moved(by: -1, audiences: audiences, parts: parts) == .first, "k at the first row should hold")
        expect(InstructionsStop(audience: .worker).moved(by: 1, audiences: audiences, parts: parts) == InstructionsStop(audience: .worker), "j at the last row should hold")
        expect(InstructionsStop(audience: .shared).moved(by: 1, audiences: [.shared], parts: parts) == InstructionsStop(audience: .shared),
               "a project's one row holds both ways")
    }

    private static func stopsShiftAlongTheRowsParts() {
        let parts: [InstructionsPart] = [.field, .remove, .openEditor]
        let field = InstructionsStop(audience: .master)
        expect(field.shifted(by: 1, parts: parts) == InstructionsStop(audience: .master, part: .remove), "l should reach the next part")
        expect(field.shifted(by: -1, parts: parts) == field, "h on the field should stay")
        expect(InstructionsStop(audience: .master, part: .openEditor).shifted(by: 1, parts: parts) == InstructionsStop(audience: .master, part: .openEditor),
               "l on the last part should hold")
    }

    private static func aVanishedPartFallsBackToTheField() {
        let save = InstructionsStop(audience: .worker, part: .save)
        expect(save.resolved(parts: [.field, .openEditor]) == InstructionsStop(audience: .worker), "a Save that is gone should resolve to the field")
        expect(save.resolved(parts: [.field, .revert, .save]) == save, "a Save that is there should stay")
    }

    private static func captionGivesEditsReason() {
        let target = InstructionsEditAvailability.available(InstructionsEditTarget(projectID: nil, sessionID: "qm-demo"))
        expect(InstructionsSettings.caption(scope: .general, edit: target).hasPrefix("Open in editor"), "an available edit should say where it opens")
        expect(InstructionsSettings.caption(scope: .general, edit: .unavailable(.noAttachedSession)).contains("Attach a Questmaster session"), "a general edit should ask for a session")
        expect(InstructionsSettings.caption(scope: .project("/tmp/a/.git"), edit: .unavailable(.noAttachedSession)).contains("this project's"), "a project edit should name the project")
        expect(InstructionsSettings.caption(scope: .project(""), edit: .unavailable(.noProject)).contains("no longer listed"), "a missing project should say so")
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        do {
            return try JSONDecoder().decode(type, from: Data(json.utf8))
        } catch {
            fail("could not decode \(T.self): \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("InstructionsSettingsTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
