import Foundation
import TotalityCore

/// A send the person asked to review on a schedule. Each occurrence becomes its own approval card;
/// nothing is ever sent on a timer.
public struct AIScheduledReview: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    /// The send each occurrence proposes. Always outward, so always reviewed.
    public let template: AIProposedAction
    public let firstDue: Date
    public let repeatsWeekly: Bool
    /// The latest occurrence already turned into a review card.
    public var handledThrough: Date?

    public var title: String { template.recipientOrTarget.map { "\(template.body.prefix(40)) · \($0)" } ?? String(template.body.prefix(60)) }

    /// Advance from the original wall time, including across daylight saving transitions.
    private func next(after date: Date, calendar: Calendar) -> Date? {
        let weeks = calendar.dateComponents([.weekOfYear], from: firstDue, to: date).weekOfYear ?? 0
        var offset = max(0, weeks)
        while let candidate = calendar.date(byAdding: .weekOfYear, value: offset, to: firstDue) {
            if candidate > date { return candidate }
            offset += 1
        }
        return nil
    }

    func dueOccurrence(at now: Date, calendar: Calendar = .current) -> Date? {
        guard firstDue <= now else { return nil }
        guard let handledThrough else { return firstDue }
        guard repeatsWeekly, let due = next(after: handledThrough, calendar: calendar), due <= now else { return nil }
        return due
    }

    func upcoming(after now: Date, count: Int, calendar: Calendar = .current) -> [Date] {
        guard count > 0 else { return [] }
        guard repeatsWeekly else { return firstDue > now && handledThrough == nil ? [firstDue] : [] }
        var dates: [Date] = []
        var cursor = max(now, handledThrough ?? now)
        while dates.count < count, let date = next(after: cursor, calendar: calendar) {
            dates.append(date)
            cursor = date
        }
        return dates
    }

    /// Finished one-time reviews drop off the list.
    var isFinished: Bool { !repeatsWeekly && handledThrough != nil }
}

/// A watch on one email thread: if the sender hasn't replied by the deadline, Ask says so.
public struct AIFollowUp: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable { case watching, replied, noReply, unknown }
    public let id: UUID
    public let threadID: String
    public let subject: String
    public let senderName: String
    public let senderEmail: String
    public let since: Date
    public let deadline: Date
    public var status: Status
}

/// Everything Ask has scheduled, sealed like its memory.
public struct AISchedules: Codable, Sendable, Equatable {
    public var reviews: [AIScheduledReview] = []
    public var followUps: [AIFollowUp] = []

    public init(reviews: [AIScheduledReview] = [], followUps: [AIFollowUp] = []) {
        self.reviews = reviews
        self.followUps = followUps
    }
}

/// One local notification Ask wants on this iPhone.
public struct AIPlannedReminder: Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    public let fireDate: Date
}

/// Puts Ask's reminders on the device. The app supplies the real one; tests use a recorder.
public protocol AIReminderScheduling: Sendable {
    func replace(with reminders: [AIPlannedReminder]) async
}

enum AIReminderPlanner {
    static let prefix = "ai."

    static func occurrence(_ id: UUID, at date: Date) -> String {
        "\(prefix)review.\(id.uuidString).\(Int(date.timeIntervalSince1970))"
    }

    /// Up to four upcoming review occurrences each, plus each watched deadline. Titles say what is
    /// due without the message text, which stays sealed.
    static func plan(_ schedules: AISchedules, now: Date) -> [AIPlannedReminder] {
        var planned: [AIPlannedReminder] = []
        for review in schedules.reviews where !review.isFinished {
            for date in review.upcoming(after: now, count: 4) {
                planned.append(AIPlannedReminder(
                    id: occurrence(review.id, at: date),
                    title: "A scheduled message is ready to review", body: "Ask Totality · Waiting for your approval", fireDate: date))
            }
        }
        for followUp in schedules.followUps where followUp.status == .watching && followUp.deadline > now {
            planned.append(AIPlannedReminder(
                id: "\(prefix)followup.\(followUp.id.uuidString)",
                title: "A follow-up is due", body: "Open Ask Totality to see whether you got a reply.",
                fireDate: followUp.deadline))
        }
        return planned.sorted { $0.fireDate < $1.fireDate }.prefix(16).map { $0 }
    }
}
