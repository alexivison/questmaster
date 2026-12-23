import Foundation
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
