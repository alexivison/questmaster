import Foundation

/// One account's plan usage as its sessions last reported it: the snapshot's `usage_limits` rows.
public struct AccountUsage: Decodable, Equatable {
    public struct Window: Equatable {
        public var usedPercent: Int
        /// When the quota starts over. Once it has passed, `usedPercent` is no longer true.
        public var resetsAt: Date
        /// When this reading was last seen.
        public var observedAt: Date

        public init(usedPercent: Int, resetsAt: Date, observedAt: Date) {
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.observedAt = observedAt
        }
    }

    public var account: String
    /// Nil until a session has reported the window.
    public var fiveHour: Window?
    public var weekly: Window?

    public init(account: String, fiveHour: Window? = nil, weekly: Window? = nil) {
        self.account = account
        self.fiveHour = fiveHour
        self.weekly = weekly
    }

    private enum CodingKeys: String, CodingKey {
        case account
        case fiveHour = "five_hour"
        case weekly
    }

    private struct WireWindow: Decodable {
        var usedPercent: Int
        var resetsAt: String
        var observedAt: String

        private enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case resetsAt = "resets_at"
            case observedAt = "observed_at"
        }

        var window: Window? {
            guard let resetsAt = TrackerSession.parseInstant(resetsAt),
                  let observedAt = TrackerSession.parseInstant(observedAt)
            else { return nil }
            return Window(usedPercent: usedPercent, resetsAt: resetsAt, observedAt: observedAt)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        account = try container.decode(String.self, forKey: .account)
        fiveHour = try container.decodeIfPresent(WireWindow.self, forKey: .fiveHour)?.window
        weekly = try container.decodeIfPresent(WireWindow.self, forKey: .weekly)?.window
    }
}
