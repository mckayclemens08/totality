import Foundation
import TotalityCore

/// One voice call, as People's Recent calls card lists it (owner, 2026-12-04: "Keep a call history so the
/// top card can show recent calls").
public struct CallRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Direction: String, Codable, Sendable {
        /// Made here and answered.
        case outgoing
        /// Made here and never answered.
        case unanswered
        /// Answered here.
        case incoming
        /// Rang here and wasn't answered.
        case missed
        /// Rang here and was declined.
        case declined
    }

    public let id: UUID
    /// The one-to-one chat the call went through, so calling back reaches the same person.
    public let room: String
    public let name: String
    public let direction: Direction
    public let startedAt: Date
    /// How long it was connected. Nil when it never connected.
    public let duration: TimeInterval?
    /// Whether it was cut off, not hung up. Nil in calls kept before this was noted.
    public let dropped: Bool?
    /// Older records and ordinary missed calls have no busy indication.
    public let missedWhileBusy: Bool?

    public init(id: UUID, room: String, name: String, direction: Direction, startedAt: Date, duration: TimeInterval?, dropped: Bool? = nil, missedWhileBusy: Bool? = nil) {
        self.id = id
        self.room = room
        self.name = name
        self.direction = direction
        self.startedAt = startedAt
        self.duration = duration
        self.dropped = dropped
        self.missedWhileBusy = missedWhileBusy
    }

    /// The row the chat itself shows. Only a missed call and one that was cut off get one, since those are the
    /// ones to call back.
    public var chatRow: ChatCallRow? {
        if dropped == true, let duration {
            return ChatCallRow(id: id, title: "Call dropped", detail: Self.minutes(duration) + " · No connection",
                               symbol: "exclamationmark.triangle", at: startedAt.addingTimeInterval(duration))
        }
        guard isMissed else { return nil }
        return ChatCallRow(id: id, title: missedWhileBusy == true ? "Missed while on another call" : "Missed voice call", detail: startedAt.formatted(date: .omitted, time: .shortened),
                           symbol: "phone", at: startedAt)
    }

    /// "42 sec", "3 min", "1 hr 2 min".
    static func minutes(_ duration: TimeInterval) -> String {
        let total = Int(duration.rounded())
        if total < 60 { return "\(total) sec" }
        return total < 3600 ? "\(total / 60) min" : "\(total / 3600) hr \(total / 60 % 60) min"
    }

    public var isMissed: Bool { direction == .missed }

    /// The full Calls page gives the time for missed calls and the length for answered calls.
    public func historyDetail(now: Date, calendar: Calendar) -> String {
        let day = Self.day(startedAt, now: now, calendar: calendar)
        if isMissed {
            let reason = missedWhileBusy == true ? "Missed while on another call" : "Missed"
            let time = DateFormatter()
            time.locale = calendar.locale ?? .current
            time.calendar = calendar
            time.timeZone = calendar.timeZone
            time.timeStyle = .short
            let when = day == "Today" || day == "Yesterday" ? day.lowercased() : day
            return "\(reason), \(when) \(time.string(from: startedAt))"
        }
        if let duration, direction == .incoming || direction == .outgoing {
            let prefix = dropped == true ? "Call dropped, " : ""
            return prefix + day + ", " + Self.minutes(duration)
        }
        return detail(now: now, calendar: calendar)
    }

    /// "Outgoing · 2:14 · Today", "Missed · Yesterday", "Incoming · 12:40 · Mon".
    public func detail(now: Date, calendar: Calendar) -> String {
        let kind: String = switch direction {
        case .outgoing: "Outgoing"
        case .unanswered: "No answer"
        case .incoming: "Incoming"
        case .missed: "Missed"
        case .declined: "Declined"
        }
        var parts = [kind]
        if let duration, duration >= 1 { parts.append(Self.length(duration)) }
        parts.append(Self.day(startedAt, now: now, calendar: calendar))
        return parts.joined(separator: " · ")
    }

    /// "0:42", "2:14", "1:02:09".
    static func length(_ duration: TimeInterval) -> String {
        let total = Int(duration.rounded())
        let hours = total / 3600, minutes = total / 60 % 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    /// Today, Yesterday, a weekday within the week, then the date.
    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        let start = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: start).day ?? 0
        if days == 1 { return "Yesterday" }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = calendar.locale ?? Locale(identifier: "en_US_POSIX")
        format.setLocalizedDateFormatFromTemplate(days > 1 && days < 7 ? "EEE" : "d MMM")
        return format.string(from: date)
    }
}

/// The call history as one record. Two copies come together as every call in either, newest first.
public struct CallHistory: MergedRecord {
    /// How many calls are kept. Older ones drop off.
    public static let limit = 100
    public var calls: [CallRecord]

    public init(calls: [CallRecord] = []) {
        self.calls = Self.tidied(calls)
    }

    public static func merged(_ one: CallHistory, _ other: CallHistory) -> CallHistory {
        CallHistory(calls: one.calls + other.calls)
    }

    static func tidied(_ calls: [CallRecord]) -> [CallRecord] {
        var seen = Set<UUID>()
        let unique = calls.filter { seen.insert($0.id).inserted }
        return Array(unique.sorted { ($0.startedAt, $0.id.uuidString) > ($1.startedAt, $1.id.uuidString) }.prefix(limit))
    }
}

/// The call history, sealed with the content key and synced across the person's devices. It lives beside
/// the contact cards under its own suffix, kind and key purpose so it can't pass for a card.
public actor CallLog {
    public static let suffix = ".calls"
    /// How a key move finds the record to seal again.
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .callLog]

    private let record: SealedRecordStore<CallHistory>
    private var pending: SealedRecordStore<CallHistory>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        // The label gives the record's ID with the key. Never change it.
        record = SealedRecordStore(store: store, rootKey: rootKey, kind: .callLog, label: "call-log", suffix: Self.suffix, purpose: .callLog)
    }

    /// Newest first. Empty when nothing's been kept, or when the record won't open.
    public func calls() -> [CallRecord] {
        ((try? record.load()) ?? nil)?.calls ?? []
    }

    /// Adds one call and returns the history as kept.
    @discardableResult
    public func add(_ call: CallRecord) throws -> [CallRecord] {
        var history = (try record.load()) ?? CallHistory()
        history = CallHistory(calls: [call] + history.calls)
        try record.write(history)
        return history.calls
    }
}

extension CallLog: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.callLog] }

    public func sealedObjectIDs() throws -> [UUID] { try record.ids() }

    public func sealedHash(of id: UUID) throws -> String? { try record.object(id)?.hash }

    public func sealedObject(_ id: UUID) throws -> SealedObject? { try record.object(id) }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? { try record.verified(id) }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        try record.take(object, ifLocalHash: expected, pending: &pending)
    }

    /// A server's word that the call log was deleted can't be proved, so it stays.
    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {}

    public func deletedObjectIDs() throws -> Set<UUID> { [] }

    public func clearDeletion(_ id: UUID) throws {}

    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        pending = try record.conflict(local: local, remote: remote)
        return .keepRemote
    }

    public func emptyOldTrash() throws {}
}
