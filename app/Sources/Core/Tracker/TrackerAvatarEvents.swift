import Foundation

/// A tracker event the class avatar answers: a master spoke, spawned a worker, sent a worker a message, or a worker reported to
/// its master.
public enum TrackerAvatarEvent: Equatable {
    /// The attached master said something new (`spoken_at` moved forward).
    case spoke
    case spawned(worker: String)
    case messaged(worker: String)
    case reported(worker: String)
}

/// Reads the avatar's events from consecutive tracker payloads, so they arrive whether or not the Worker Log is open.
/// The first payload, an attach and a switch to another session are a baseline: they show no events, so a session's
/// existing workers and exchanges don't replay.
public struct TrackerAvatarEventDetector {
    /// The `last_exchange` kinds the tracker writes: a message from a master to a worker, and a worker's report.
    private enum ExchangeKind {
        static let instructions = "instructions"
        static let report = "report"
    }

    private let catalog: TrackerAvatarCatalog
    private var previousRows: [String: TrackerSession]?
    private var previousAttachedID: String?
    /// The newest `spoken_at` seen on the attached session, so one message is one event.
    private var heardAt: Date?

    public init(catalog: TrackerAvatarCatalog) {
        self.catalog = catalog
    }

    /// The events between the last payload and `rows`, for the attached session when it shows an avatar.
    public mutating func observe(_ rows: [TrackerSession], attachedID: String?) -> [TrackerAvatarEvent] {
        let before = previousRows
        let sameAttachment = attachedID == previousAttachedID
        previousRows = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        previousAttachedID = attachedID
        let attached = attachedID.flatMap { id in rows.first { $0.id == id } }
        let heardBefore = sameAttachment ? heardAt : nil
        heardAt = [heardBefore, attached?.spokenAt].compactMap { $0 }.max()
        guard let before, sameAttachment, let attachedID, let master = attached,
              catalog.classID(for: master) != nil else {
            return []
        }
        // Speech comes first: a master says what it is about to do before it does it.
        var events: [TrackerAvatarEvent] = []
        if before[attachedID] != nil, let spokenAt = master.spokenAt, heardBefore.map({ spokenAt > $0 }) ?? true {
            events.append(.spoke)
        }
        return events + rows.filter { $0.parentID == attachedID }.flatMap { self.events(for: $0, before: before) }
    }

    private func events(for worker: TrackerSession, before: [String: TrackerSession]) -> [TrackerAvatarEvent] {
        guard let previous = before[worker.id] else {
            return [.spawned(worker: worker.id)]
        }
        guard let exchange = worker.lastExchange, exchange != previous.lastExchange else {
            return []
        }
        switch exchange.kind {
        case ExchangeKind.instructions: return [.messaged(worker: worker.id)]
        case ExchangeKind.report: return [.reported(worker: worker.id)]
        default: return []
        }
    }
}
