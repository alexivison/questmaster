import Foundation

/// The worker tag in the Worker Log's bottom block: one worker's plate, with its portrait, its title, the
/// model and effort it runs on, and its health. It names the worker whose tab is selected, or a
/// master's only worker, whose tabs are hidden. The All tab never shows it.
public struct WorkerTag: Equatable {
    /// The worker's row: the app draws its ring and portrait from it.
    public let worker: TrackerSession
    /// The worker's whole title, not the capped name the tabs and the log's lines draw: the tag has the room, and the app
    /// truncates it by width.
    public let title: String

    public init(worker: TrackerSession, title: String) {
        self.worker = worker
        self.title = title
    }

    /// Two tags are equal when they would draw the same. A change to a row field the tag does not draw (the snippet, the
    /// activity, the timestamps) leaves the tag equal, so the store keeps the tag it has, and nothing observing it runs
    /// again on the next tracker push.
    public static func == (lhs: WorkerTag, rhs: WorkerTag) -> Bool {
        lhs.drawn == rhs.drawn
    }

    /// What the tag draws, each field one of its views reads, so a change to one that can alter the screen is a change here.
    /// The id is among them: the dock keys its view by the worker, so two workers never compare equal.
    private var drawn: Drawn {
        Drawn(
            id: worker.id,
            title: title,
            agent: worker.agent,
            status: TrackerStatusClassifier.classify(worker),
            compacting: TrackerCompactingOverlay.isShown(for: worker),
            portrait: portrait,
            runtime: runtime,
            runsAsTUI: runsAsTUI,
            healthScore: healthScore,
            clock: TurnClock(worker)
        )
    }

    /// The tag for what the log shows, or nil when it shows none: a selected tab names its worker, and with no tab
    /// selected only a master's single worker has a tag (with two or more, nil is the All tab). A worker with no row
    /// has none either.
    public static func resolve(workers: [WorkerLogWorker], selectedID: String?, rows: [TrackerSession]) -> WorkerTag? {
        let named: WorkerLogWorker?
        if let selectedID {
            named = workers.first { $0.id == selectedID }
        } else {
            named = workers.count == 1 ? workers.first : nil
        }
        guard let named, let row = rows.first(where: { $0.id == named.id }) else {
            return nil
        }
        let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkerTag(worker: row, title: title.isEmpty ? named.name : title)
    }

    public var portrait: SessionPortrait? {
        SessionPortrait(session: worker)
    }

    /// The model, by its display name (`ModelDisplayName`), and then the effort the tag names. Each is what the harness reported, else what the worker was
    /// launched with on request, on its own: a worker that reported a model but no effort shows the model and the
    /// effort it was asked for. One that has neither shows nothing for it, so the list is empty when nothing is known.
    public var runtime: [String] {
        [
            Self.known(worker.model).map { ModelDisplayName.name(for: $0, reported: worker.modelName) }
                ?? Self.known(worker.requestedModel).map { ModelDisplayName.name(for: $0) },
            Self.known(worker.reasoningEffort) ?? Self.known(worker.requestedReasoningEffort),
        ].compactMap { $0 }
    }

    private static func known(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The worker's health score (0 hand off, 1 fresh), which fills the pips under the title; nil draws none.
    public var healthScore: Double? {
        worker.healthScore
    }

    /// Whether the worker runs as a TUI: only then does the tag carry the TUI badge. A headless worker and a row that
    /// reports no mode show none.
    public var runsAsTUI: Bool {
        HeadlessJump.runsAsTUI(worker)
    }
}

/// The drawn fields of a tag, see `WorkerTag.drawn`.
private struct Drawn: Equatable {
    let id: String
    let title: String
    let agent: String
    let status: TrackerStatusClassification
    let compacting: Bool
    let portrait: SessionPortrait?
    let runtime: [String]
    let runsAsTUI: Bool
    let healthScore: Double?
    let clock: TurnClock
}

/// The source `TrackerSession.duration(at:)` reads the turn's time from. It takes the first one set, in this order, so
/// only that one can change what the tag draws.
public enum TurnClock: Equatable, Sendable {
    case since(Date)
    case seed(Int)
    case text(String)

    public init(_ worker: TrackerSession) {
        if let since = worker.elapsedSince {
            self = .since(since)
        } else if let seed = worker.elapsedSeedMS {
            self = .seed(seed)
        } else {
            self = .text(worker.duration)
        }
    }

    /// The turn's time as `h:mm:ss`, counted to `date` from an instant, else the seed, else the reported text.
    public func duration(at date: Date) -> String {
        switch self {
        case .since(let since):
            return TrackerSession.formatElapsed(max(0, Int(date.timeIntervalSince(since) * 1000))) ?? ""
        case .seed(let milliseconds):
            return TrackerSession.formatElapsed(milliseconds) ?? ""
        case .text(let text):
            return text
        }
    }
}
