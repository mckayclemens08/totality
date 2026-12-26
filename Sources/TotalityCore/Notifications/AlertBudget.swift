import CryptoKit
import Foundation

/// Counts iOS's 64 pending local notification limit across every module with one priority order
/// (NOTE-08, BG-05): Clock (alarms & timers) > Calendar > Tasks > Remind me > Health > Weather > other.
public enum AlertBudget {
    /// iOS keeps at most 64 pending local notifications per app.
    public static let systemLimit = 64

    /// Priority rank; lower number wins when space is tight.
    public static func priority(for module: ModuleID) -> Int {
        switch module {
        case .clock: 0
        case .calendar: 1
        case .tasks: 2
        case .reader, .messages, .mail, .social: 3 // Remind me & item reminders
        case .health: 4
        case .weather: 5
        default: 6
        }
    }

    public struct Entry: Equatable, Sendable {
        public let id: String
        public let module: ModuleID
        public let fireDate: Date

        public init(id: String, module: ModuleID, fireDate: Date) {
            self.id = id
            self.module = module
            self.fireDate = fireDate
        }
    }

    public struct Allocation: Equatable, Sendable {
        /// Entries that fit in the system budget.
        public let scheduled: [Entry]
        /// Entries deferred because higher-priority or earlier alerts filled the limit.
        public let deferred: [Entry]

        public var deferredCount: Int { deferred.count }

        public func deferredCount(for module: ModuleID) -> Int {
            deferred.filter { $0.module == module }.count
        }
    }

    /// Selects up to `limit` alerts by priority, breaking ties by earliest fire date, then ID.
    public static func allocate(_ entries: [Entry], limit: Int = systemLimit) -> Allocation {
        let cap = max(0, limit)
        let sorted = entries.sorted { lhs, rhs in
            let lp = priority(for: lhs.module)
            let rp = priority(for: rhs.module)
            if lp != rp { return lp < rp }
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.id < rhs.id
        }
        return Allocation(
            scheduled: Array(sorted.prefix(cap)),
            deferred: Array(sorted.dropFirst(cap))
        )
    }

    /// How many slots remain for a module after accounting for existing higher-or-equal priority counts.
    public static func remainingSlots(usedByHigherPriority: Int, limit: Int = systemLimit) -> Int {
        max(0, limit - max(0, usedByHigherPriority))
    }
}
