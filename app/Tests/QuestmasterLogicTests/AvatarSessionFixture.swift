import Foundation
import QuestmasterCore

/// Tracker sessions decoded from the payload's JSON, for the class avatar's tests.
enum AvatarSessionFixture {
    static func session(
        id: String = "qm-1",
        agent: String = "claude",
        sessionClass: String? = "bard",
        state: String = "working",
        status: String = "active",
        parentID: String = "",
        tool: String? = nil,
        exchange: (kind: String, at: String)? = nil,
        activeSubagents: Int = 0,
        activity: String? = nil,
        lastMessage: (text: String, at: String, final: Bool)? = nil,
        spokenAt: String? = nil
    ) throws -> TrackerSession {
        var fields: [String: Any] = [
            "id": id,
            "title": id,
            "status": status,
            "state": state,
            "agent": agent,
            "parent_id": parentID,
            "worker_count": 0,
            "elapsed_ms": 0,
        ]
        if let sessionClass {
            fields["class"] = sessionClass
        }
        if let tool {
            fields["cast"] = ["tool": tool, "started_at": "2026-10-28T09:00:00Z", "typical_ms": 0]
        }
        if let exchange {
            fields["last_exchange"] = ["kind": exchange.kind, "at": exchange.at]
        }
        fields["active_subagents"] = activeSubagents
        if let activity {
            fields["latest_activity"] = activity
        }
        if let lastMessage {
            fields["last_message"] = ["text": lastMessage.text, "at": lastMessage.at, "final": lastMessage.final]
        }
        if let spokenAt {
            fields["spoken_at"] = spokenAt
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let session = try? JSONDecoder().decode(TrackerSession.self, from: data) else {
            throw TestFailure("a session should decode")
        }
        return session
    }
}
