import Foundation

/// A memo table that cannot grow without bound: it holds at most `limit` entries and, on reaching the limit, drops them all and starts
/// over. A clear-at-cap table needs no recency bookkeeping on a hit, and its working sets (the lines one page measures) are far below
/// the limit, so a flush only costs a recompute. Safe to call from any thread.
public final class BoundedCache<Key: Hashable, Value> {
    public let limit: Int
    private var entries: [Key: Value] = [:]
    private let lock = NSLock()

    public init(limit: Int) {
        precondition(limit > 0, "a cache needs room for one entry")
        self.limit = limit
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// The value held for `key`, else `compute()` stored under it. `compute` runs outside the lock, so two callers racing on one key may
    /// both compute it; the values must be equal.
    public func value(for key: Key, compute: () -> Value) -> Value {
        lock.lock()
        let held = entries[key]
        lock.unlock()
        if let held {
            return held
        }
        let value = compute()
        lock.lock()
        if entries.count >= limit {
            entries.removeAll(keepingCapacity: true)
        }
        entries[key] = value
        lock.unlock()
        return value
    }
}
