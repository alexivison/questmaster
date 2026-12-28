import Foundation
import QuestmasterCore
import Testing

/// The class `animation.json` files, read from the app's resources, for the class avatar's tests.
enum AvatarAnimationFixture {
    /// A class's file as a JSON object, so a test can edit it before it is decoded.
    static func classJSON(_ classID: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/App/Resources/Sprites/\(classID)/animation.json")
        return try json(at: url, named: "\(classID)'s animation.json")
    }

    /// A familiar's bundled file as a JSON object, from `Resources/Familiars/<class>/`, so a test can read or edit it before it is decoded.
    static func familiarJSON(_ classID: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/App/Resources/Familiars/\(classID)/animation.json")
        return try json(at: url, named: "\(classID)'s familiar animation.json")
    }

    /// A familiar's bundled small size as a JSON object, from `Resources/Familiars/<class>/company/<size>/`: the same art drawn at that size's
    /// scale.
    static func companySizeJSON(_ classID: String, _ size: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/App/Resources/Familiars/\(classID)/company/\(size)/animation.json")
        return try json(at: url, named: "\(classID)'s \(size) company animation.json")
    }

    /// The director's fixture as a JSON object, so a test can edit it before it is decoded. It is the bard's file as it shipped before
    /// his redo (hand-timed blocks, fidgets, a still idle), kept in the tests so the director's cases don't move when a class's art
    /// changes. The catalog gives it the bard's class ID.
    static func bardJSON() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/avatar-director-fixture.json")
        return try json(at: url, named: "the director's fixture")
    }

    private static func json(at url: URL, named name: String) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TestFailure("\(name) should read as a JSON object at \(url.path)")
        }
        return json
    }

    static func decode(_ json: [String: Any]) throws -> TrackerAvatarAnimation {
        try TrackerAvatarAnimation(data: JSONSerialization.data(withJSONObject: json))
    }

    static func decodeFamiliar(_ json: [String: Any]) throws -> TrackerAvatarAnimation {
        try TrackerAvatarAnimation(data: JSONSerialization.data(withJSONObject: json), kind: .familiar)
    }

    /// The bundled familiar for `classID`, decoded as a familiar's file.
    static func familiar(_ classID: String = "bard") throws -> TrackerAvatarAnimation {
        try decodeFamiliar(familiarJSON(classID))
    }

    /// A catalog that gives the bard its class art and the bard's master its familiar, the Imp.
    static func catalogWithFamiliar() -> TrackerAvatarCatalog {
        catalog { try TrackerAvatarCatalog(animations: ["bard": bard()], familiars: ["bard": familiar()]) }
    }

    static func bard() throws -> TrackerAvatarAnimation {
        try decode(bardJSON())
    }

    /// A redone class's small set of poses, made from the director's fixture: no spellsong, release, catching or bow, and talking
    /// in the bow's shape and timing.
    static func smallSetJSON() throws -> [String: Any] {
        var json = try bardJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        poses["12-talking"] = poses["12-bow"]
        for name in ["07-spellsong", "08-release", "10-catching", "12-bow"] {
            poses.removeValue(forKey: name)
        }
        json["poses"] = poses
        return json
    }

    /// A catalog that gives the bard the small set.
    static func smallSetCatalog() -> TrackerAvatarCatalog {
        catalog { try catalog(decode(smallSetJSON())) }
    }

    /// The bard's file with one pose's JSON edited, decoded.
    static func bard(editing name: String, _ edit: @escaping (inout [String: Any]) -> Void) throws -> TrackerAvatarAnimation {
        try bard(editing: [name: edit])
    }

    /// The bard's file with several poses' JSON edited, decoded: each pose's name maps to its edit.
    static func bard(editing edits: [String: (inout [String: Any]) -> Void]) throws -> TrackerAvatarAnimation {
        var json = try bardJSON()
        var poses = json["poses"] as? [String: Any] ?? [:]
        for (name, edit) in edits {
            var pose = poses[name] as? [String: Any] ?? [:]
            edit(&pose)
            poses[name] = pose
        }
        json["poses"] = poses
        return try decode(json)
    }

    /// A catalog that gives the bard `animation`.
    static func catalog(_ animation: TrackerAvatarAnimation) -> TrackerAvatarCatalog {
        TrackerAvatarCatalog(animations: ["bard": animation])
    }

    /// A catalog that gives the bard its class art.
    static func catalog() -> TrackerAvatarCatalog {
        catalog { try catalog(bard()) }
    }

    /// The catalog `make` returns. Files that do not decode fail the test and leave the catalog empty, so a suite can keep one catalog.
    private static func catalog(_ make: () throws -> TrackerAvatarCatalog) -> TrackerAvatarCatalog {
        do {
            return try make()
        } catch {
            fail("the fixture's catalog should decode: \(error)")
            return TrackerAvatarCatalog(animations: [:])
        }
    }

    /// The bard's catalog with every finish taken out, for a class whose casts never finish.
    static func catalogWithoutFinishes() -> TrackerAvatarCatalog {
        catalog {
            var json = try bardJSON()
            var poses = json["poses"] as? [String: Any] ?? [:]
            for name in poses.keys {
                guard var pose = poses[name] as? [String: Any] else {
                    continue
                }
                pose.removeValue(forKey: "finish")
                poses[name] = pose
            }
            json["poses"] = poses
            return try catalog(decode(json))
        }
    }
}
