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

    @Test func theCalendarPartSaysItsMethodAndTheFileIsStillAttached() throws {
        for method in ["REQUEST", "REPLY", "CANCEL"] {
            let calendar = "BEGIN:VCALENDAR\r\nMETHOD:\(method)\r\nEND:VCALENDAR\r\n"
            let draft = try #require(MailInvitationMailer.draft(
                InvitationMail(from: "me@example.com", to: ["sam@example.com"], subject: "Lunch", body: "Lunch", calendar: calendar),
                address: "me@example.com", outside: []
            ))
            let raw = String(decoding: MailWriter.write(draft, fromAddress: "me@example.com", message: UUID(), date: Date()), as: UTF8.self)
            let type = "Content-Type: text/calendar; method=\(method); charset=UTF-8"
            #expect(raw.contains("Content-Type: multipart/alternative"))
            #expect(raw.components(separatedBy: type).count == 3)
            #expect(raw.contains("Content-Disposition: attachment;\r\n filename=\"invite.ics\""))
            // To the server, for someone outside: a bare type it accepts today, and the method beside it.
            let file = try #require(draft.attachments.first)
            #expect(MailWriter.mimeType(file) == "text/calendar" && MailWriter.calendarMethod(file) == method)
        }
        let ordinary = MailDraftAttachment(name: "trip.ics", mimeType: "text/calendar", data: Data("x".utf8))
        #expect(MailWriter.calendarMethod(ordinary) == nil)
    }
}
