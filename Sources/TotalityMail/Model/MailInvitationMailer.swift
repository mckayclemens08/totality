import Foundation
import TotalityCore

/// Carries the Calendar's invitations as ordinary mail, from the address the Calendar names.
@MainActor
public final class MailInvitationMailer: InvitationMailer {
    private let account: MailAccountModel

    public init(account: MailAccountModel) {
        self.account = account
    }

    public var ownAddresses: [String] {
        let mailbox = account.current.mailbox
        return ([mailbox.address] + mailbox.outsideAccounts.map(\.address)).filter { !$0.isEmpty }
    }

    public func send(_ mail: InvitationMail) async -> [String] {
        let model = account.current
        guard let draft = Self.draft(mail, address: model.mailbox.address, outside: model.mailbox.outsideAccounts),
              let result = try? await model.send(draft) else { return [] }
        return result.recipients.filter(\.outcome.left).map(\.address.address)
    }

    /// Nil when `from` isn't one of the person's addresses, so nothing is sent from another one.
    static func draft(_ mail: InvitationMail, address: String, outside: [OutsideAccountLabel]) -> MailDraft? {
        let from = mail.from.lowercased()
        let account = outside.first { $0.address.lowercased() == from }
        guard account != nil || address.lowercased() == from, !mail.to.isEmpty else { return nil }
        let file = MailDraftAttachment(name: "invite.ics", mimeType: mail.method.map(MailWriter.calendarType) ?? "text/calendar", data: Data(mail.calendar.utf8))
        return MailDraft(
            to: mail.to.map { MailAddress(address: $0) }, subject: mail.subject, body: mail.body,
            attachments: [file], from: account?.id
        )
    }
}
