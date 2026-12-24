import AppKit
import QuestmasterCore

/// The app-wide decoded sprite cache. One byte-bounded, priority-aware LRU keeps the attached avatar and company ahead of speculative art.
enum TrackerAvatarCachePriority: Int, Hashable {
    case incidental = 0
    case speculativeCompany = 1
    case activeCompany = 2
    case directlySelectable = 3
    case attachedCompany = 4
    case attachedAvatar = 5
}

@MainActor
final class TrackerAvatarFrameCache {
    static let shared = TrackerAvatarFrameCache()
    static let maximumRetainedBytes = 128 * 1_048_576

    private struct Key: Hashable {
        let ownerID: UUID
        let name: String
    }

    private struct PoseKey: Hashable {
        let ownerID: UUID
        let pose: TrackerAvatarPose
    }

    private struct Entry {
        let image: CGImage
        let byteCount: Int
        let pose: TrackerAvatarPose?
        let affectsPreparedPose: Bool
        var priority: TrackerAvatarCachePriority
        var access: UInt64
    }

    private var entries: [Key: Entry] = [:]
    private var preparedPoses: Set<PoseKey> = []
    private var retainedBytes = 0
    private var accessClock: UInt64 = 0

    private init() {}

    func image(ownerID: UUID, name: String) -> CGImage? {
        let key = Key(ownerID: ownerID, name: name)
        guard var entry = entries[key] else {
            return nil
        }
        entry.access = nextAccess()
        entries[key] = entry
        return entry.image
    }

    func isPrepared(ownerID: UUID, pose: TrackerAvatarPose) -> Bool {
        preparedPoses.contains(PoseKey(ownerID: ownerID, pose: pose))
    }

    func setPosePriorities(ownerID: UUID, priorities: [TrackerAvatarPose: TrackerAvatarCachePriority]) {
        setPriorities(ownerID: ownerID) { pose in pose.flatMap { priorities[$0] } ?? .incidental }
    }

    private func setPriorities(ownerID: UUID, resolve: (TrackerAvatarPose?) -> TrackerAvatarCachePriority) {
        for key in entries.keys.filter({ $0.ownerID == ownerID }) {
            guard var entry = entries[key] else { continue }
            let priority = resolve(entry.pose)
            if priority.rawValue > entry.priority.rawValue {
                entry.access = nextAccess()
            }
            entry.priority = priority
            entries[key] = entry
        }
        trimToLimit()
    }

    func insert(
        ownerID: UUID,
        name: String,
        image: CGImage,
        priority: TrackerAvatarCachePriority,
        pose: TrackerAvatarPose?,
        affectsPreparedPose: Bool = true
    ) {
        let key = Key(ownerID: ownerID, name: name)
        if var existing = entries[key] {
            existing.access = nextAccess()
            existing.priority = priority
            entries[key] = existing
            return
        }
        let byteCount = image.width * image.height * 4
        guard byteCount > 0, byteCount <= Self.maximumRetainedBytes else {
            return
        }
        entries[key] = Entry(image: image, byteCount: byteCount, pose: pose, affectsPreparedPose: affectsPreparedPose,
                             priority: priority, access: nextAccess())
        retainedBytes += byteCount
        trimToLimit()
    }

    func insertPrefetched(
        _ frames: [(name: String, image: CGImage)],
        ownerID: UUID,
        priority: TrackerAvatarCachePriority,
        pose: TrackerAvatarPose
    ) {
        for frame in frames {
            insert(ownerID: ownerID, name: frame.name, image: frame.image, priority: priority, pose: pose)
        }
        let poseKey = PoseKey(ownerID: ownerID, pose: pose)
        let allFramesRetained = frames.allSatisfy { entries[Key(ownerID: ownerID, name: $0.name)] != nil }
        if allFramesRetained {
            preparedPoses.insert(poseKey)
        } else {
            preparedPoses.remove(poseKey)
        }
    }

    private func trimToLimit() {
        while retainedBytes > Self.maximumRetainedBytes,
              let oldest = entries.min(by: { left, right in
                  if left.value.priority != right.value.priority {
                      return left.value.priority.rawValue < right.value.priority.rawValue
                  }
                  return left.value.access < right.value.access
              }) {
            entries.removeValue(forKey: oldest.key)
            retainedBytes -= oldest.value.byteCount
            if oldest.value.affectsPreparedPose, let pose = oldest.value.pose {
                preparedPoses.remove(PoseKey(ownerID: oldest.key.ownerID, pose: pose))
            }
        }
    }

    private func nextAccess() -> UInt64 {
        accessClock &+= 1
        return accessClock
    }
}

/// Posted, with the sprites as its object, when a pose's frames have been decoded into the cache and the pose is ready to draw.
extension Notification.Name {
    static let trackerAvatarArtReady = Notification.Name("QuestmasterTrackerAvatarArtReady")
}
