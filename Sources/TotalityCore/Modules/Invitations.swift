import Foundation

/// An invitation, or the answer to one, ready to go out as ordinary mail with a calendar file.
public struct InvitationMail: Equatable, Sendable {
    /// One of the person's own addresses.
    public let from: String
    public let to: [String]
    public let subject: String
    public let body: String
    /// The iCalendar text to attach.
    public let calendar: String

    public init(from: String, to: [String], subject: String, body: String, calendar: String) {
        self.from = from
        self.to = to
        self.subject = subject
        self.body = body
        self.calendar = calendar
    }

    /// REQUEST, REPLY or CANCEL, as the file says. Mail says it too, so other apps show their buttons.
    public var method: String? {
        calendar.split(whereSeparator: \.isNewline).first { $0.hasPrefix("METHOD:") }
            .map { String($0.dropFirst(7)) }
            .flatMap { ["REQUEST", "REPLY", "CANCEL"].contains($0) ? $0 : nil }
    }
}

/// Mail, as the Calendar sees it: the app hands it over, so no module imports another.
/// Nothing calls `send` without the person tapping to send.
@MainActor
public protocol InvitationMailer: AnyObject {
    /// The addresses the person can send from, the usual one first. Empty while Mail can't send.
    var ownAddresses: [String] { get }
    /// Sends it, and returns the addresses it left for.
    func send(_ mail: InvitationMail) async -> [String]
}
