import Foundation

/// Where the cursor lands when its row leaves the list (a session deleted, from the page, the tracker or the CLI), decided from the rows
/// the list held before and the ids it holds now:
///
/// - a worker: the next worker of its group, else the group's master;
/// - a master (its workers go with it): the next master after it, else the master before it.
///
/// A candidate that is not listed now (a master deleted with its workers) is skipped for the next in the order, so a worker whose master went too
/// falls to the masters' rule. The rule is the tracker's `nextActiveAfterDeleteID` in kind, over the page's two-level tree.
public enum DashboardCursorRecovery {
    /// The row the cursor lands on in place of `lost`, or nil when no row of `before` that `listed` still holds can take it (the caller lands the
    /// cursor as it does on opening).
    public static func neighbour(of lost: String, before: [DashboardNavRow], listed: Set<String>) -> String? {
        guard let index = before.firstIndex(where: { $0.id == lost }) else {
            return nil
        }
        let row = before[index]
        func alive(_ candidates: some Sequence<DashboardNavRow>) -> String? {
            candidates.first { listed.contains($0.id) }?.id
        }
        if !row.isMaster {
            let laterWorkers = before[(index + 1)...].prefix { !$0.isMaster && $0.groupID == row.groupID }
            if let worker = alive(laterWorkers) ?? alive(before.filter { $0.isMaster && $0.groupID == row.groupID }) {
                return worker
            }
        }
        let masters = before.filter(\.isMaster)
        let masterIndex = masters.lastIndex { $0.groupID == row.groupID }
        let after = masterIndex.map { masters[($0 + 1)...] } ?? []
        let beforeIt = masterIndex.map { masters[..<$0].reversed() } ?? []
        return alive(after) ?? alive(beforeIt)
    }
}
