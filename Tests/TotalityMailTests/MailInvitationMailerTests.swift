import Foundation
import Testing
import TotalityCore
@testable import TotalityMail

@MainActor struct MailInvitationMailerTests {
    @Test func anInvitationLeavesOnlyFromAnAddressThePersonOwns() throws {
        let outside = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "other@example.com")
        func draft(from: String) -> MailDraft? {
            MailInvitationMailer.draft(
                InvitationMail(from: from, to: ["sam@example.com"], subject: "Invitation: Lunch", body: "Lunch", calendar: "BEGIN:VCALENDAR"),
                address: "me@example.com", outside: [outside]
            )
        }
        let own = try #require(draft(from: "me@example.com"))
        #expect(own.from == nil && own.to.map(\.address) == ["sam@example.com"])
        #expect(own.attachments.map(\.mimeType) == ["text/calendar"])
        #expect(draft(from: "Other@example.com")?.from == outside.id)
        #expect(draft(from: "stranger@example.com") == nil)
    }
}
