import Foundation

/// The worker tag pinned at the top of the Worker Log, under the Action chip: one worker's portrait, its title, the
/// model and effort it runs on, and how long its current turn has run. It names the worker whose tab is selected, or a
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

    /// The model and then the effort the tag names. Each is what the harness reported, else what the worker was
    /// launched with on request, on its own: a worker that reported a model but no effort shows the model and the
    /// effort it was asked for. One that has neither shows nothing for it, so the list is empty when nothing is known.
    public var runtime: [String] {
        [(worker.model, worker.requestedModel), (worker.reasoningEffort, worker.requestedReasoningEffort)].compactMap { reported, requested in
            [reported, requested]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
    }

    /// Whether the worker runs as a TUI: only then does the tag carry the TUI badge. A headless worker and a row that
    /// reports no mode show none.
    public var runsAsTUI: Bool {
        HeadlessJump.runsAsTUI(worker)
    }

    /// Whether the worker is working: only then does the tag carry a turn time, and the app counts it each second.
    public var isWorking: Bool {
        TrackerStatusClassifier.classify(worker).kind == .working
    }

    /// How long the worker's current turn has run at `now`, as the plates draw it ("12m56s", "01h30m" from an hour), or
    /// nil while the worker is not working: the time belongs to a turn in flight, so an idle, stopped, blocked or done
    /// worker shows none. It counts from the instant the turn began (`elapsedSince`), so the app can redraw it each second.
    public func turnTime(at now: Date) -> String? {
        guard isWorking else {
            return nil
        }
        let elapsed = worker.duration(at: now)
        return elapsed.isEmpty ? nil : TrackerSession.unitTime(elapsed)
    }
}
