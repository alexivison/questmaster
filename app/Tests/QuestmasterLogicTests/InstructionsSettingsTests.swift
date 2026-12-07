import Foundation
import QuestmasterCore

struct InstructionsSettingsTests {
    static func run() {
        presenceDecodesTheSnapshotShape()
        trackerRowsCarryTheirPresence()
        generalRowsReadCustomDefaultAndEmpty()
        projectRowsReadSetAndEmpty()
        onlyARowWithAFileOffersClearOrReset()
        resetAndClearLabelsFollowTheSlot()
        rowsRunSharedMasterWorker()
        stopsMoveBetweenRowsAndKeepTheAction()
        stopsShiftBetweenEditAndClear()
        aVanishedClearFallsBackToEdit()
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
        let rows = InstructionsSettings.rows(scope: scope, presence: InstructionsPresence(master: true))
        expect(rows.map(\.stateLabel) == ["empty", "set", "empty"], "project rows should read empty or set, got \(rows.map(\.stateLabel))")
    }

    private static func onlyARowWithAFileOffersClearOrReset() {
        let rows = InstructionsSettings.rows(scope: .general, presence: InstructionsPresence(master: true))
        expect(rows.map(\.actions) == [[.edit], [.edit, .clear], [.edit]], "only the Master row has a file, so only it offers Clear, got \(rows.map(\.actions))")
    }

    private static func resetAndClearLabelsFollowTheSlot() {
        let general = InstructionsSettings.rows(scope: .general, presence: .none)
        expect(general.map(\.removeLabel) == ["Clear", "Reset", "Reset"], "a general master or worker slot resets to its default; shared clears, got \(general.map(\.removeLabel))")
        let project = InstructionsSettings.rows(scope: .project("/tmp/a/.git"), presence: .none)
        expect(project.map(\.removeLabel) == ["Clear", "Clear", "Clear"], "every project slot clears, got \(project.map(\.removeLabel))")
    }

    private static func rowsRunSharedMasterWorker() {
        let rows = InstructionsSettings.rows(scope: .general, presence: .none)
        expect(rows.map(\.title) == ["Shared", "Master", "Worker"], "rows should run Shared, Master, Worker, got \(rows.map(\.title))")
        expect(rows.map(\.audience.rawValue) == ["shared", "master", "worker"], "audiences should carry their wire names")
    }

    private static func stopsMoveBetweenRowsAndKeepTheAction() {
        let all = InstructionsPresence(shared: true, master: true, worker: true)
        let sharedClear = InstructionsStop(audience: .shared, action: .clear)
        expect(sharedClear.moved(by: 1, presence: all) == InstructionsStop(audience: .master, action: .clear), "j should keep Clear while the next row has a file")
        expect(sharedClear.moved(by: 1, presence: InstructionsPresence(shared: true)) == InstructionsStop(audience: .master), "j should land on Edit when the next row has no file")
        expect(InstructionsStop.first.moved(by: -1, presence: all) == .first, "k at the first row should hold")
        expect(InstructionsStop(audience: .worker).moved(by: 1, presence: all) == InstructionsStop(audience: .worker), "j at the last row should hold")
    }

    private static func stopsShiftBetweenEditAndClear() {
        let master = InstructionsPresence(master: true)
        let edit = InstructionsStop(audience: .master)
        expect(edit.shifted(by: 1, presence: master) == InstructionsStop(audience: .master, action: .clear), "l should reach Clear when the row has a file")
        expect(edit.shifted(by: -1, presence: master) == edit, "h on Edit should stay on Edit")
        expect(edit.shifted(by: 1, presence: .none) == edit, "l should stay on Edit when the row has no file")
        expect(InstructionsStop(audience: .master, action: .clear).shifted(by: -1, presence: master) == edit, "h should return from Clear to Edit")
    }

    private static func aVanishedClearFallsBackToEdit() {
        let clear = InstructionsStop(audience: .worker, action: .clear)
        expect(clear.resolved(presence: .none) == InstructionsStop(audience: .worker), "a Clear whose file is gone should resolve to Edit")
        expect(clear.resolved(presence: InstructionsPresence(worker: true)) == clear, "a Clear with a file should stay")
    }

    private static func captionGivesEditsReason() {
        let target = InstructionsEditAvailability.available(InstructionsEditTarget(projectID: nil, sessionID: "qm-demo"))
        expect(InstructionsSettings.caption(scope: .general, edit: target).hasPrefix("Edit opens"), "an available edit should say where it opens")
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
