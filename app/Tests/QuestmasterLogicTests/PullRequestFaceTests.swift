import Foundation
import QuestmasterCore

/// The marks a pull request draws (`PullRequestDisplayRow.gitMark`, `reviewMark`, `ciTone`): one mapping for the Watcher, the Battle Report's pane and
/// its list lines, checked across every state.
struct PullRequestFaceTests {
    static func run() {
        gitMarksCoverEveryState()
        reviewMarksCoverEveryReview()
        ciTonesCoverEveryCI()
        staleAndInaccessibleRowsDimTheSemanticColours()
        aListLineIsTheWatchersMarksInOnePlace()
        aLineIsDrawnForEveryRowTheWatcherLists()
        stateSummaryNamesTheThreeFacts()
        print("PullRequestFaceTests: all tests passed")
    }

    private static func display(_ status: [String: Any]) -> PullRequestDisplayRow {
        PullRequestModelsTests.display(PullRequestModelsTests.row(1, status: status))
    }

    private static func gitMarksCoverEveryState() {
        let cases: [(String, [String: Any], PullRequestMark?)] = [
            ("open", PullRequestModelsTests.status(state: "open"), PullRequestMark(glyph: .gitOpen, tone: .green)),
            ("draft", PullRequestModelsTests.status(state: "open", draft: true), PullRequestMark(glyph: .gitDraft, tone: .outline)),
            ("merged", PullRequestModelsTests.status(state: "merged"), PullRequestMark(glyph: .gitMerged, tone: .merged)),
            ("closed", PullRequestModelsTests.status(state: "closed"), PullRequestMark(glyph: .gitClosed, tone: .red)),
            ("open with conflicts", PullRequestModelsTests.status(state: "open", conflicts: true), PullRequestMark(glyph: .ringChanges, tone: .red)),
            ("draft with conflicts", PullRequestModelsTests.status(state: "open", draft: true, conflicts: true), PullRequestMark(glyph: .ringChanges, tone: .red)),
            ("merged with conflicts is merged", PullRequestModelsTests.status(state: "merged", conflicts: true), PullRequestMark(glyph: .gitMerged, tone: .merged)),
            ("unknown", PullRequestModelsTests.status(state: "future"), nil),
            ("inaccessible", PullRequestModelsTests.status(reason: "forbidden"), nil),
        ]
        for (name, status, mark) in cases {
            expect(display(status).gitMark == mark, "git mark of a \(name) pull request, got \(String(describing: display(status).gitMark))")
        }
        expect(PullRequestModelsTests.display(PullRequestModelsTests.row(1)).gitMark == nil, "a pull request not polled yet has no git mark")
    }

    private static func reviewMarksCoverEveryReview() {
        let cases: [(String, PullRequestMark)] = [
            ("approved", PullRequestMark(glyph: .ringApproved, tone: .green)),
            ("changes_requested", PullRequestMark(glyph: .ringChanges, tone: .red)),
            ("commented", PullRequestMark(glyph: .comment, tone: .outline)),
            ("review_required", PullRequestMark(glyph: .ringWaiting, tone: .amber)),
            ("none", PullRequestMark(glyph: .ringWaiting, tone: .amber)),
            ("future", PullRequestMark(glyph: .ringWaiting, tone: .amber)),
        ]
        for (raw, mark) in cases {
            expect(display(PullRequestModelsTests.status(review: raw)).reviewMark == mark, "review mark of \(raw)")
        }
    }

    private static func ciTonesCoverEveryCI() {
        let cases: [(String, PullRequestTone)] = [("success", .green), ("failure", .red), ("pending", .amber), ("none", .line), ("future", .line)]
        for (raw, tone) in cases {
            expect(display(PullRequestModelsTests.status(ci: raw)).ciTone == tone, "CI tone of \(raw)")
        }
    }

    /// A stale row draws every icon and the CI word in the row look's own colour, but a pull request with no CI keeps the design's dim grey.
    private static func staleAndInaccessibleRowsDimTheSemanticColours() {
        let stale = display(PullRequestModelsTests.status(state: "merged", review: "approved", ci: "success", stale: true))
        expect(stale.gitMark?.tone == .rowDim && stale.reviewMark.tone == .rowDim && stale.ciTone == .rowDim, "a stale row is dimmed throughout")
        expect(stale.gitMark?.glyph == .gitMerged && stale.reviewMark.glyph == .ringApproved, "dimming keeps the glyphs")
        expect(display(PullRequestModelsTests.status(ci: "none", stale: true)).ciTone == .line, "a stale row with no CI keeps the dim grey")
        expect(stale.dimsTitle && DashboardPullRequestLine(row: stale).dimsLabel, "a stale row's title is dimmed with its marks, in the list line too")
        expect(!display(PullRequestModelsTests.status(review: "approved", ci: "success")).dimsTitle, "a current row's title is not dimmed")
        expect(display(PullRequestModelsTests.status(reason: "saml")).dimsTitle, "an inaccessible row's title is dimmed")
        let inaccessible = display(PullRequestModelsTests.status(review: "approved", ci: "failure", reason: "saml"))
        expect(inaccessible.reviewMark.tone == .rowDim && inaccessible.ciTone == .rowDim, "an inaccessible row is dimmed")
    }

    /// The case a user reported: the same pull requests read two ways. A line's marks are the row's marks, for every state, so the list cannot say
    /// 'green check' (CI) where the Watcher's row says 'comment bubble' (review) and a yellow `CI`.
    private static func aListLineIsTheWatchersMarksInOnePlace() {
        let rows: [PullRequestDisplayRow] = [
            display(PullRequestModelsTests.status(state: "open", review: "commented", ci: "pending")),
            display(PullRequestModelsTests.status(state: "open", review: "review_required", ci: "pending")),
            display(PullRequestModelsTests.status(state: "merged", review: "approved", ci: "none")),
            display(PullRequestModelsTests.status(state: "open", review: "changes_requested", ci: "failure", draft: true, conflicts: true)),
            display(PullRequestModelsTests.status(state: "merged", review: "approved", ci: "success", stale: true)),
        ]
        for row in rows {
            let line = DashboardPullRequestLine(row: row)
            expect(line.git == row.gitMark && line.review == row.reviewMark && line.ci == row.ciTone, "the line's marks are the row's, got \(line)")
        }
        let line = DashboardPullRequestLine(row: rows[0])
        expect(line.review == PullRequestMark(glyph: .comment, tone: .outline) && line.ci == .amber, "a commented review with CI running is the grey bubble and an amber CI")
    }

    /// Decided 2026-12-16 (the user): the Watcher, the list and the dock show the same pull requests, so every row has a line.
    private static func aLineIsDrawnForEveryRowTheWatcherLists() {
        let closed = DashboardPullRequestLine(row: display(PullRequestModelsTests.status(state: "closed")))
        expect(closed.git == PullRequestMark(glyph: .gitClosed, tone: .red) && closed.ci != nil, "a closed row has the Watcher's closed mark, got \(closed)")
        let inaccessible = DashboardPullRequestLine(row: display(PullRequestModelsTests.status(reason: "forbidden")))
        expect(inaccessible.git == nil && inaccessible.review == nil && inaccessible.ci == nil, "an inaccessible row has no marks")
        expect(inaccessible.dimsLabel && inaccessible.summary == "No access", "and its label is dimmed, got \(inaccessible)")
        let unpolled = DashboardPullRequestLine(row: PullRequestModelsTests.display(PullRequestModelsTests.row(1)))
        expect(unpolled.git == nil && unpolled.ci == nil && unpolled.dimsLabel, "a row not polled yet has no marks and a dimmed label")
        expect(unpolled.label.hasPrefix("#1 ") && unpolled.url != nil, "it still names the pull request and opens it, got \(unpolled)")
    }

    private static func stateSummaryNamesTheThreeFacts() {
        let row = display(PullRequestModelsTests.status(state: "open", review: "changes_requested", ci: "failure", draft: true, conflicts: true))
        expect(row.stateSummary == "draft, has merge conflicts, changes requested, CI failing", "got \(row.stateSummary)")
        expect(display(PullRequestModelsTests.status(state: "merged", review: "approved", ci: "none")).stateSummary == "merged, approved, no CI", "merged summary")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("PullRequestFaceTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
