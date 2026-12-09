import Foundation
import QuestmasterCore

struct ConversationTests {
    static func run() {
        requestSendsTheSessionAndOnlyAskedForLimit()
        payloadDropsEntriesItCannotReadAndKeepsTheRest()
        rowSignalDecodesAndIsOptional()
        cacheAsksForAMasterWhoseConversationMovedOnce()
        cacheAsksAgainWhenTheRowMovesAndKeepsWhatItHoldsMeanwhile()
        cacheIgnoresWorkersAndRowsWithoutAConversation()
        cacheFailureRulesAndReset()
        cacheKeepsOnlyListedSessions()
    }

    private static let t0 = ISO8601DateFormatter().date(from: "2026-12-09T10:00:00Z")!

    private static func master(id: String = "m1", at: Date? = nil, role: String = "master") -> TrackerSession {
        TrackerSession(id: id, title: "Master", repoName: "Repo", role: role, conversationAt: at)
    }

    private static func payload(_ id: String, _ count: Int, truncated: Bool = false) -> ConversationPayload {
        ConversationPayload(
            sessionID: id,
            entries: (0..<count).map { ConversationEntry(role: $0 % 2 == 0 ? .user : .agent, text: "m\($0)", at: t0.addingTimeInterval(Double($0))) },
            truncated: truncated
        )
    }

    private static func requestSendsTheSessionAndOnlyAskedForLimit() {
        var cache = DashboardConversationCache()
        guard let plain = cache.next(for: master(at: t0)) else {
            expect(false, "a master with a conversation is read")
            return
        }
        let sent = plain.jsonObject(id: "c1")
        let data = sent["data"] as? [String: Any]
        expect(sent["method"] as? String == "conversation" && sent["id"] as? String == "c1", "the method is conversation, got \(sent)")
        expect(data?["session_id"] as? String == "m1" && data?["limit"] == nil, "no limit is sent unless asked for, got \(String(describing: data))")
        cache.reset()
        let limited = cache.next(for: master(at: t0), limit: 7)?.jsonObject(id: "c2")
        expect((limited?["data"] as? [String: Any])?["limit"] as? Int == 7, "an asked-for limit is sent")
    }

    private static func payloadDropsEntriesItCannotReadAndKeepsTheRest() {
        let json = """
        {"session_id":"m1","truncated":true,"entries":[
          {"role":"user","text":"fix it\\nnow","at":"2026-12-09T10:00:00Z"},
          {"role":"system","text":"unknown role","at":"2026-12-09T10:00:01Z"},
          {"role":"agent","text":"bad time","at":"yesterday"},
          {"role":"agent","text":"done","at":"2026-12-09T10:00:02.250Z"}
        ]}
        """
        let decoded = try? JSONDecoder().decode(ConversationPayload.self, from: Data(json.utf8))
        expect(decoded?.sessionID == "m1" && decoded?.truncated == true, "session and truncated decode")
        expect(decoded?.entries.map(\.text) == ["fix it\nnow", "done"] && decoded?.entries.map(\.role) == [.user, .agent], "unreadable entries are dropped, got \(String(describing: decoded?.entries))")
        let empty = try? JSONDecoder().decode(ConversationPayload.self, from: Data(#"{"session_id":"m1","entries":[]}"#.utf8))
        expect(empty?.entries.isEmpty == true && empty?.truncated == false, "no entries and no truncated decode")
        let none = try? JSONDecoder().decode(ConversationPayload.self, from: Data(#"{"session_id":"m1"}"#.utf8))
        expect(none?.entries.isEmpty == true, "a reply with no entries key decodes")
    }

    private static func rowSignalDecodesAndIsOptional() {
        func row(_ extra: String) -> TrackerSession? {
            let json = """
            {"id":"m1","title":"M","status":"active","elapsed_ms":0,"worker_count":0\(extra)}
            """
            return try? JSONDecoder().decode(TrackerSession.self, from: Data(json.utf8))
        }
        expect(row(#","conversation_at":"2026-12-09T10:00:00Z""#)?.conversationAt == t0, "conversation_at decodes")
        expect(row("") != nil && row("")?.conversationAt == nil, "a row without conversation_at (an older daemon) decodes with none")
        expect(row(#","conversation_at":7"#)?.conversationAt == nil && row(#","conversation_at":7"#) != nil, "a malformed conversation_at does not break the row")
    }

    private static func cacheAsksForAMasterWhoseConversationMovedOnce() {
        var cache = DashboardConversationCache()
        let session = master(at: t0)
        guard let request = cache.next(for: session) else {
            expect(false, "a first read is asked for")
            return
        }
        expect(cache.next(for: session) == nil, "a read that is out is not asked for again")
        expect(!cache.isCurrent(session) && cache.entries(for: session).isEmpty, "nothing is held before the reply")
        cache.receive(payload("m1", 3, truncated: true), for: request)
        expect(cache.isCurrent(session) && cache.entries(for: session).map(\.text) == ["m0", "m1", "m2"], "the reply is held for the row it was read for")
        expect(cache.isTruncated(for: session), "truncated is held")
        expect(cache.next(for: session) == nil, "a current conversation is not read again")
    }

    private static func cacheAsksAgainWhenTheRowMovesAndKeepsWhatItHoldsMeanwhile() {
        var cache = DashboardConversationCache()
        let first = master(at: t0)
        cache.receive(payload("m1", 2), for: cache.next(for: first)!)
        let moved = master(at: t0.addingTimeInterval(30))
        expect(!cache.isCurrent(moved) && cache.entries(for: moved).count == 2, "a newer row is not current, and the old entries stay to show meanwhile")
        guard let again = cache.next(for: moved) else {
            expect(false, "a newer conversation_at is read")
            return
        }
        cache.receive(payload("m1", 4), for: again)
        expect(cache.isCurrent(moved) && cache.entries(for: moved).count == 4, "the newer reply replaces the old")
    }

    private static func cacheIgnoresWorkersAndRowsWithoutAConversation() {
        var cache = DashboardConversationCache()
        expect(cache.next(for: master(id: "w1", at: t0, role: "worker")) == nil, "a worker is not read")
        expect(cache.next(for: master(at: nil)) == nil, "a row with no conversation_at is not read")
        expect(cache.next(for: nil) == nil, "no session, no read")
    }

    private static func cacheFailureRulesAndReset() {
        var cache = DashboardConversationCache()
        let session = master(at: t0)
        cache.fail(ServeClientError.connect("down"))
        expect(!cache.unsupported && cache.next(for: session) != nil, "a failed read does not stop later ones")
        expect(cache.next(for: session) == nil, "but the same conversation_at is not asked for twice after a failure")
        cache.reset()
        expect(cache.next(for: session) != nil, "opening the page asks again")
        cache.fail(ServeClientError.unknownMethod("conversation"))
        expect(cache.unsupported && cache.next(for: master(at: t0.addingTimeInterval(5))) == nil, "an older daemon that does not know the method is not asked")
        cache.reset()
        expect(!cache.unsupported, "reset tries the method again")
    }

    private static func cacheKeepsOnlyListedSessions() {
        var cache = DashboardConversationCache()
        let a = master(id: "a", at: t0)
        let b = master(id: "b", at: t0)
        cache.receive(payload("a", 1), for: cache.next(for: a)!)
        cache.receive(payload("b", 1), for: cache.next(for: b)!)
        cache.keep(["a"])
        expect(cache.entries(for: a).count == 1 && cache.entries(for: b).isEmpty, "a session that left the page loses its conversation")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("ConversationTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
