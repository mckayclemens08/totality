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

    /// The latest occurrence at or before `now` that hasn't been offered yet.
    func dueOccurrence(at now: Date) -> Date? {
        guard firstDue <= now else { return nil }
        var latest = firstDue
        if repeatsWeekly {
            let weeks = Int(now.timeIntervalSince(firstDue) / (7 * 86_400))
            latest = firstDue.addingTimeInterval(TimeInterval(weeks) * 7 * 86_400)
        }
        if let handledThrough, latest <= handledThrough { return nil }
        return latest
    }

    /// The next occurrences after `now`, for notifications and the Upcoming list.
    func upcoming(after now: Date, count: Int) -> [Date] {
        guard repeatsWeekly else { return firstDue > now && handledThrough == nil ? [firstDue] : [] }
        var date = firstDue
        while date <= now { date = date.addingTimeInterval(7 * 86_400) }
        return (0..<count).map { date.addingTimeInterval(TimeInterval($0) * 7 * 86_400) }
    }

    /// Finished one-time reviews drop off the list.
    var isFinished: Bool { !repeatsWeekly && handledThrough != nil }
}

/// A watch on one email thread: if the sender hasn't replied by the deadline, Ask says so.
public struct AIFollowUp: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable { case watching, replied, noReply }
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

    /// Up to four upcoming review occurrences each, plus each watched deadline. Titles say what is
    /// due without the message text, which stays sealed.
    static func plan(_ schedules: AISchedules, now: Date) -> [AIPlannedReminder] {
        var planned: [AIPlannedReminder] = []
        for review in schedules.reviews where !review.isFinished {
            let who = review.template.recipientOrTarget ?? "someone"
            for date in review.upcoming(after: now, count: 4) {
                planned.append(AIPlannedReminder(
                    id: "\(prefix)review.\(review.id.uuidString).\(Int(date.timeIntervalSince1970))",
                    title: "Review your message to \(who)", body: "Ask Totality · Waiting for your approval", fireDate: date))
            }
        }
        for followUp in schedules.followUps where followUp.status == .watching && followUp.deadline > now {
            planned.append(AIPlannedReminder(
                id: "\(prefix)followup.\(followUp.id.uuidString)",
                title: "Follow-up · \(followUp.subject)", body: "Open Ask Totality to see whether \(followUp.senderName) replied.",
                fireDate: followUp.deadline))
        }
        return planned.sorted { $0.fireDate < $1.fireDate }.prefix(16).map { $0 }
    }
}
