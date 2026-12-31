import Foundation

/// One thing Ask has for later, as Tasks' Upcoming shows it. Nothing here ever sends by itself.
public struct AILaterItem: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A scheduled review that came due and waits for a yes, with the reminder that opens it in Ask.
        case needsReview(reminder: String)
        case planned
        /// What became of a reply Ask was watching for.
        case outcome
    }

    public let id: UUID
    public let kind: Kind
    public let title: String
    public let detail: String
    public let date: Date
    public var canCancel: Bool { kind == .planned }
}

extension AIModel {
    public var laterItems: [AILaterItem] { laterItems(now: Date()) }

    func laterItems(now: Date, calendar: Calendar = .current) -> [AILaterItem] {
        let due: [AILaterItem] = needsReview.compactMap { message in
            guard let proposal = message.proposal, let reminder = proposal.metadata["occurrence"] else { return nil }
            return AILaterItem(id: message.id, kind: .needsReview(reminder: reminder),
                               title: proposal.recipientOrTarget ?? proposal.title,
                               detail: message.text + " · " + String(proposal.body.prefix(80)), date: message.date)
        }
        let reviews: [AILaterItem] = schedules.reviews.filter { !$0.isFinished }.map { review in
            // One that's due and not yet a card keeps its first date, so it stays listed and can be cancelled.
            AILaterItem(id: review.id, kind: .planned, title: review.title,
                        detail: review.repeatsWeekly ? "Every week, reviewed each time" : "Once",
                        date: review.upcoming(after: now, count: 1, calendar: calendar).first ?? review.firstDue)
        }
        let replies: [AILaterItem] = schedules.followUps.map { followUp in
            let watching = followUp.status == .watching
            let state = switch followUp.status {
            case .watching: "Alert if no reply"
            case .replied: "Replied"
            case .unknown: "Couldn’t check"
            case .noReply: "No reply"
            }
            return AILaterItem(id: followUp.id, kind: watching ? .planned : .outcome,
                               title: "Check for \(followUp.senderName)’s reply",
                               detail: "\(followUp.subject) · \(state)", date: followUp.deadline)
        }
        return (due + reviews + replies).sorted { $0.date < $1.date }
    }
}
