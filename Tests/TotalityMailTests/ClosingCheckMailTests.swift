import Foundation
import Testing
@testable import TotalityMail

@Suite("Closing check — Mail")
struct ClosingCheckMailTests {
    private let me = MailAddress(address: "test_account1@usetotality.com")
    private let them = MailAddress(address: "test_account2@usetotality.com")
    private let thread = UUID()

    private func mail(from: MailAddress, to: MailAddress, at: TimeInterval, folder: MailFolder) -> MailMessage {
        MailMessage(conversationID: thread, from: from, to: [to], subject: "Cabin", date: Date(timeIntervalSince1970: at),
                    body: .plain("Hello"), route: .betweenAccounts, marks: MailMarks(folder: folder))
    }

    @MainActor @Test func aSentMailOnlyClaimsNoReplyFromASavedResultWithNoAnswer() {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        let sent = mail(from: me, to: them, at: 100, folder: .sent)
        model.mailbox.address = me.address
        model.mailbox.messages = [sent]
        // Nothing saved, as after a restart.
        #expect(model.sentStatus(for: sent).isEmpty)
        model.lastDeliveryMessageID = sent.id
        model.lastDelivery = [MailDeliveryRow(subject: "Cabin", recipient: .init(address: them, outcome: .mayHaveSent))]
        #expect(model.sentStatus(for: sent).map(\.detail) == ["No reply yet"])
        model.mailbox.messages = [sent, mail(from: them, to: me, at: 200, folder: .inbox)]
        #expect(model.sentStatus(for: sent).isEmpty)
    }

    @Test func todaysTimeFollowsThePhonesClock() {
        let now = Date()
        #expect(MailRow.timestamp(now, now: now) == now.formatted(date: .omitted, time: .shortened))
    }

    @MainActor @Test func aMailHoldingOnlyTheSignatureOpensToType() {
        var draft = MailDraft(body: "")
        draft.to = [them]
        let signed = MailComposer.signed(draft, with: "Sent from Totality")
        #expect(!signed.opensAsPreview)
        var written = draft
        written.body = "See you there"
        #expect(MailComposer.signed(written, with: "Sent from Totality").opensAsPreview)
        #expect(!draft.opensAsPreview)
    }
}
