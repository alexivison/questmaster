import Foundation
import QuestmasterCore
import Testing

/// Records `message` as an issue at the caller's line when `condition` is false or throws, and lets the test go on, so one run reports every
/// failed check. A test that cannot go on without a value takes it with `try #require(...)`, or `try list.at(index)` for an element.
func expect(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () throws -> String,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    do {
        if try !condition() {
            fail(try message(), sourceLocation: sourceLocation)
        }
    } catch {
        fail("the check threw \(error)", sourceLocation: sourceLocation)
    }
}

/// Records `message` as an issue at the caller's line. It returns, so a guard that cannot go on ends with `return fail(...)`, or with
/// `throw TestFailure(...)` where a value is due.
func fail(_ message: String, sourceLocation: SourceLocation = #_sourceLocation) {
    Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
}

/// Ends the test it is thrown in; Swift Testing records it as that test's issue.
struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

extension RandomAccessCollection {
    /// The element at `index`. A result shorter than the test expects fails that test; a plain subscript would trap and end the whole run.
    func at(_ index: Index) throws -> Element {
        guard indices.contains(index) else {
            throw TestFailure("no element at \(index): there are \(count)")
        }
        return self[index]
    }
}

/// The files the tests read, found from this file's path so they do not depend on the directory the run starts in.
enum TestFiles {
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// A golden of the Go↔Swift wire contract, from `internal/serve/testdata`.
    static func contractFixture(_ name: String) throws -> Data {
        try Data(contentsOf: repositoryRoot.appendingPathComponent("internal/serve/testdata").appendingPathComponent(name))
    }
}

/// The calendar the tests read clock times in.
let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    return calendar
}()

/// 09:00 in Tokyo on a day of 2026, plus `seconds`.
func tokyoMorning(month: Int, day: Int, plus seconds: TimeInterval) -> Date {
    DateComponents(calendar: tokyo, timeZone: tokyo.timeZone, year: 2026, month: month, day: day, hour: 9).date!.addingTimeInterval(seconds)
}

/// A key press as the keymap reads it.
func keyPress(_ character: String?, _ modifiers: Set<Keymap.Modifier> = [], keyCode: UInt16 = 0) -> Keymap.KeyPress {
    Keymap.KeyPress(keyCode: keyCode, character: character, modifiers: modifiers)
}

/// `date` as the daemon stamps a feed entry: RFC 3339 with fractions.
func feedTimestamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

/// A worker's feed entry at `date`.
func feedEntry(
    at date: Date, _ worker: String, _ kind: String, _ text: String, title: String?,
    summary: String? = nil, reason: String? = nil, subagentID: String? = nil
) -> WorkerFeedEntry {
    WorkerFeedEntry(
        timestamp: feedTimestamp(date), workerID: worker, workerTitle: title, kind: kind, text: text,
        summary: summary, reason: reason, subagentID: subagentID
    )
}

/// The title of the two-worker fixtures' `w1` and `w2`.
func twoWorkerTitle(_ worker: String) -> String {
    worker == "w1" ? "Worker One" : "Worker Two"
}

/// An entry of the Dashboard's feed fixtures: 8 December, titled by the worker's id.
func dashboardFeedEntry(_ seconds: TimeInterval, _ worker: String, _ kind: String, _ text: String) -> WorkerFeedEntry {
    feedEntry(at: tokyoMorning(month: 12, day: 8, plus: seconds), worker, kind, text, title: worker)
}

/// A pull request of the watch list, decoded from its JSON. `watchers` are (session id, when it started watching);
/// `status` comes from `PullRequestModelsTests.status`, nil for one not polled yet.
func pullRequestRow(
    _ number: Int, host: String = "github.com", owner: String = "owner", repo: String = "repo",
    watchers: [(String, String)], status: [String: Any]?
) throws -> PullRequestRow {
    var object: [String: Any] = [
        "key": "\(host)/owner/repo#\(number)", "host": host, "owner": owner, "repo": repo, "number": number,
        "watchers": watchers.map { ["session_id": $0.0, "added_at": $0.1] },
    ]
    if let status { object["status"] = status }
    return try JSONDecoder().decode(PullRequestRow.self, from: JSONSerialization.data(withJSONObject: object))
}
