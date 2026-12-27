import Foundation

public struct RuntimeSnapshot {
    public var tracker: TrackerSnapshot
    public var connection: ConnectionState
    public var observedLabel: String
    public var sourceLabel: String
    public var tick: Int

    /// A snapshot starts connected: a store fed directly (a test, a benchmark) has no backend to wait for. The app's
    /// runtime connection reports `.connecting` as it starts.
    public static func empty(sourceLabel: String) -> RuntimeSnapshot {
        RuntimeSnapshot(
            tracker: TrackerSnapshot(repos: []),
            connection: .connected,
            observedLabel: "",
            sourceLabel: sourceLabel,
            tick: 0
        )
    }

    /// Merges the update, returning false when it changed nothing — callers
    /// use that to skip observer notification entirely. A connection state alone leaves the tracker as it was, so a
    /// reconnect keeps the last one, except an incompatible backend's, which empties it: nothing it sent applies.
    @discardableResult
    public mutating func apply(_ update: RuntimeUpdate) -> Bool {
        var changed = false
        if let connection = update.connection, connection != self.connection {
            self.connection = connection
            changed = true
        }
        var tracker = update.tracker
        if case .incompatible = update.connection {
            tracker = TrackerSnapshot(repos: [])
        }
        if let tracker, tracker != self.tracker {
            self.tracker = tracker
            changed = true
        }
        if let observedLabel = update.observedLabel, observedLabel != self.observedLabel {
            self.observedLabel = observedLabel
            changed = true
        }
        if changed {
            tick += 1
        }
        return changed
    }
}

public struct RuntimeUpdate {
    public var tracker: TrackerSnapshot?
    public var tmuxHooks: TmuxHookUpdate?
    public var observedLabel: String?
    /// Set by the serve client: the wire carries no connection state.
    public var connection: ConnectionState?

    public init(
        tracker: TrackerSnapshot? = nil,
        tmuxHooks: TmuxHookUpdate? = nil,
        observedLabel: String? = nil,
        connection: ConnectionState? = nil
    ) {
        self.tracker = tracker
        self.tmuxHooks = tmuxHooks
        self.observedLabel = observedLabel
        self.connection = connection
    }
}
