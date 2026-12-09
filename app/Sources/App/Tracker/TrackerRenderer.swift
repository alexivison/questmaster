import AppKit
import QuestmasterCore

struct TrackerStatusStyle: Equatable {
    let classification: TrackerStatusClassification
    /// The portrait ring's colour: the status's, or the compacting colour while a compaction overlays it.
    let color: NSColor
    /// Whether a compaction overlays the status (`TrackerCompactingOverlay`); `kind` is still the status underneath.
    var isCompacting = false

    var kind: TrackerStatusKind {
        classification.kind
    }

    /// The colour a working ring completes in as the session stops working: the done colour once it is done, else
    /// none, and the ring completes in the cast amber.
    var finishColor: NSColor? {
        kind == .done ? AppPalette.trackerDone : nil
    }

    /// The portrait's ring: a pulse while compacting, else the status's own.
    var ring: TrackerPortraitRing {
        .ring(status: kind, compacting: isCompacting)
    }
}

/// Equatable, as the group is, so a plate whose row did not change is not drawn again (`TrackerSessionRow`).
struct TrackerRenderedSession: Equatable {
    let session: TrackerSession
    let status: TrackerStatusStyle
    let groupColor: NSColor
    let recolorEditHint: String?
}

struct TrackerRenderGroup: Equatable {
    let root: TrackerRenderedSession
    let workers: [TrackerRenderedSession]
}

struct TrackerRenderedRepo {
    let repo: TrackerRepo
    let color: NSColor
    let groups: [TrackerRenderGroup]
}

/// A shell row, with the repo it was listed under (used by session details and standalone panel previews).
struct TrackerRenderedShell {
    let rendered: TrackerRenderedSession
    let repoName: String
}

/// The tracker's rows: the masters and workers by repo, drawn as plates, then the shells under all of them.
struct TrackerRenderedTracker {
    let repos: [TrackerRenderedRepo]
    let shells: [TrackerRenderedShell]
}

/// The tracker's session-derived rows, shared by SwiftUI body updates, selection recovery, keyboard navigation and the avatar.
/// Quest-only and connection-only updates leave `repos` alone and reuse this projection.
struct TrackerRenderProjection {
    private(set) var tracker = TrackerRenderedTracker(repos: [], shells: [])
    private(set) var sessions: [TrackerSession] = []
    /// The rows the cursor and Cmd+1..9 walk: `sessions` without the workers shown as circles under their master.
    private(set) var selectableRows: [TrackerSession] = []

    private var sourceRepos: [TrackerRepo]?

    #if DEBUG
    private(set) var trackerProjectionCount = 0
    #endif

    init(snapshot: RuntimeSnapshot) {
        _ = update(snapshot: snapshot)
    }

    /// Re-derives the rows when the snapshot's sessions changed; returns whether they did.
    @discardableResult
    mutating func update(snapshot: RuntimeSnapshot) -> Bool {
        guard sourceRepos != snapshot.tracker.repos else {
            return false
        }
        sourceRepos = snapshot.tracker.repos
        tracker = TrackerRenderer.tracker(snapshot)
        sessions = TrackerRenderer.flatSessions(in: tracker)
        selectableRows = TrackerSessionShortcuts.selectableSessions(sessions)
        #if DEBUG
        trackerProjectionCount += 1
        #endif
        return true
    }
}

enum TrackerRenderer {
    private static let leadingDateRegex = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}"#)

    static func tracker(_ snapshot: RuntimeSnapshot, recolorPreview: TrackerInlineRecolorState? = nil) -> TrackerRenderedTracker {
        let snapshotRepos = snapshot.tracker.repos
        let repos = snapshotRepos.compactMap { repo -> TrackerRenderedRepo? in
            let repoColor = color(for: repo, recolorPreview: recolorPreview)
            let groups = renderGroups(
                TrackerShellSection.plateSessions(in: repo),
                repoColor: repoColor,
                repoIsUngrouped: isUngrouped(repo),
                recolorPreview: recolorPreview
            )
            return groups.isEmpty ? nil : TrackerRenderedRepo(repo: repo, color: repoColor, groups: groups)
        }
        let shells = TrackerShellSection.rows(in: snapshotRepos).map { row in
            TrackerRenderedShell(
                rendered: TrackerRenderedSession(
                    session: row.session,
                    status: status(for: row.session),
                    // The panel's project bar colour when the shell is attached: its own colour, else the shell grey. A shell
                    // never takes its repo's colour.
                    groupColor: shellTint(for: row.session) ?? AppPalette.muted,
                    recolorEditHint: nil
                ),
                repoName: row.repoName
            )
        }
        return TrackerRenderedTracker(repos: repos, shells: shells)
    }

    /// The colour a shell's own display colour gives its row's title (every state) and, attached, the tag's bar; nil
    /// for a shell with none.
    static func shellTint(for session: TrackerSession) -> NSColor? {
        ShellRowStyle.tintName(displayColor: session.displayColor).flatMap(AppPalette.displayColor)
    }

    /// Every row in the order the cursor and the Cmd+N numbers walk: each plate group's master and workers, repo by
    /// repo, then the shells.
    static func flatSessions(in tracker: TrackerRenderedTracker) -> [TrackerSession] {
        let plates = tracker.repos.flatMap { repo in
            repo.groups.flatMap { group in
                [group.root.session] + group.workers.map(\.session)
            }
        }
        return plates + tracker.shells.map(\.rendered.session)
    }

    static func status(for session: TrackerSession) -> TrackerStatusStyle {
        status(classification: TrackerStatusClassifier.classify(session), compacting: TrackerCompactingOverlay.isShown(for: session))
    }

    /// The style of a status already classified (a Battle Report row holds the classification and whether a compaction overlays it).
    static func status(classification: TrackerStatusClassification, compacting: Bool) -> TrackerStatusStyle {
        TrackerStatusStyle(
            classification: classification,
            color: compacting ? AppPalette.trackerCompacting : color(for: classification.kind),
            isCompacting: compacting
        )
    }

    /// The session's elapsed time, shown only while it works.
    static func durationLabel(for session: TrackerSession, now: Date = Date()) -> String {
        guard status(for: session).kind == .working else {
            return ""
        }
        return durationLabel(clock: TurnClock(session), now: now)
    }

    /// The label of a turn's clock, which the caller holds only while its session works.
    static func durationLabel(clock: TurnClock?, now: Date = Date()) -> String {
        guard let clock else {
            return ""
        }
        let value = clock.duration(at: now).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            return ""
        }
        if value.contains("T") || Self.leadingDateRegex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil {
            return ""
        }
        return value.count > 16 ? "" : value
    }

    static func snippet(for session: TrackerSession) -> String {
        TrackerRowText.snippet(for: session)
    }

    private static func renderGroups(
        _ sessions: [TrackerSession],
        repoColor: NSColor,
        repoIsUngrouped: Bool,
        recolorPreview: TrackerInlineRecolorState?
    ) -> [TrackerRenderGroup] {
        let parentIDs = Set(sessions.map(\.id))
        var workersByParent: [String: [TrackerSession]] = [:]
        for session in sessions where isChildWorker(session) && parentIDs.contains(session.parentID) {
            workersByParent[session.parentID, default: []].append(session)
        }

        var groups: [TrackerRenderGroup] = []
        for session in sessions {
            if isChildWorker(session) && parentIDs.contains(session.parentID) {
                continue
            }
            groups.append(render(
                session,
                workers: workersByParent[session.id] ?? [],
                repoColor: repoColor,
                repoIsUngrouped: repoIsUngrouped,
                recolorPreview: recolorPreview
            ))
        }
        return groups
    }

    private static func render(
        _ session: TrackerSession,
        workers: [TrackerSession],
        repoColor: NSColor,
        repoIsUngrouped: Bool,
        recolorPreview: TrackerInlineRecolorState?
    ) -> TrackerRenderGroup {
        let groupColor = displayColor(
            for: session,
            repoColor: repoColor,
            repoIsUngrouped: repoIsUngrouped,
            recolorPreview: recolorPreview
        )
        let renderedWorkers = workers.map { worker in
            TrackerRenderedSession(
                session: worker,
                status: status(for: worker),
                groupColor: groupColor,
                recolorEditHint: recolorEditHint(for: worker, recolorPreview: recolorPreview)
            )
        }
        return TrackerRenderGroup(
            root: TrackerRenderedSession(
                session: session,
                status: status(for: session),
                groupColor: groupColor,
                recolorEditHint: recolorEditHint(for: session, recolorPreview: recolorPreview)
            ),
            workers: renderedWorkers
        )
    }

    private static func recolorEditHint(
        for session: TrackerSession,
        recolorPreview: TrackerInlineRecolorState?
    ) -> String? {
        guard let recolorPreview, session.id == recolorPreview.target.sessionID else {
            return nil
        }
        switch recolorPreview.scope {
        case .session:
            return "color edit: h/l cycle, enter set, esc cancel"
        case .repo:
            return "repo color: h/l cycle, enter set, esc cancel"
        }
    }

    /// A session's colour: its own, else its project's. With neither, or ungrouped, it is the text grey, as Settings
    /// shows a project with no colour.
    private static func displayColor(
        for session: TrackerSession,
        repoColor: NSColor,
        repoIsUngrouped: Bool,
        recolorPreview: TrackerInlineRecolorState?
    ) -> NSColor {
        if let color = previewColor(for: session, recolorPreview: recolorPreview) {
            return color
        }
        if let color = AppPalette.displayColor(session.displayColor) {
            return color
        }
        if repoIsUngrouped {
            return AppPalette.muted
        }
        if let color = AppPalette.displayColor(session.repoColor) {
            return color
        }
        if !session.repoColor.isEmpty {
            return repoColor
        }
        return AppPalette.muted
    }

    /// A group's colour as `displayColor(for:repoColor:repoIsUngrouped:recolorPreview:)` chooses it with no recolour preview, from the names a
    /// Battle Report row holds (`DashboardGroupColor`), so the page needs no tracker render. `testDashboardGroupColorMatchesTheTrackerRender`
    /// holds the two together.
    static func groupColor(_ inputs: DashboardGroupColor) -> NSColor {
        if let color = AppPalette.displayColor(inputs.sessionColor) {
            return color
        }
        if inputs.isUngrouped {
            return AppPalette.muted
        }
        if let color = AppPalette.displayColor(inputs.projectColor) {
            return color
        }
        if !inputs.projectColor.isEmpty {
            return AppPalette.displayColor(inputs.repoColor) ?? AppPalette.muted
        }
        return AppPalette.muted
    }

    private static func color(
        for repo: TrackerRepo,
        recolorPreview: TrackerInlineRecolorState?
    ) -> NSColor {
        if let recolorPreview,
           recolorPreview.scope == .repo,
           repoMatchesPreview(repo, recolorPreview: recolorPreview),
           let color = AppPalette.displayColor(recolorPreview.previewColor) {
            return color
        }
        guard !isUngrouped(repo), let color = AppPalette.displayColor(repo.color) else {
            return AppPalette.muted
        }
        return color
    }

    private static func previewColor(
        for session: TrackerSession,
        recolorPreview: TrackerInlineRecolorState?
    ) -> NSColor? {
        guard let recolorPreview else {
            return nil
        }
        switch recolorPreview.scope {
        case .session:
            guard session.id == recolorPreview.target.sessionID else {
                return nil
            }
        case .repo:
            guard session.repoIdentity == recolorPreview.target.repoIdentity,
                  session.displayColor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
        }
        return AppPalette.displayColor(recolorPreview.previewColor)
    }

    private static func repoMatchesPreview(_ repo: TrackerRepo, recolorPreview: TrackerInlineRecolorState) -> Bool {
        repo.id == recolorPreview.target.repoIdentity
            || repo.sessions.contains { $0.repoIdentity == recolorPreview.target.repoIdentity }
    }

    private static func isUngrouped(_ repo: TrackerRepo) -> Bool {
        repo.isUngrouped
    }

    private static func isChildWorker(_ session: TrackerSession) -> Bool {
        roleLabel(session.role) == "worker" && !session.parentID.isEmpty
    }

    private static func roleLabel(_ role: String) -> String {
        SessionRoleKind(role: role).rawValue
    }

    static func color(for kind: TrackerStatusKind) -> NSColor {
        switch kind {
        case .working:
            return AppPalette.trackerWorking
        case .blocked:
            return AppPalette.trackerBlocked
        case .done:
            return AppPalette.trackerDone
        case .needsInput:
            return AppPalette.trackerNeedsInput
        case .error:
            return AppPalette.trackerError
        case .idle, .stopped:
            return AppPalette.inert
        }
    }
}
