#if DEBUG
import Foundation
import Testing
import PDFKit
import SwiftUI
import TotalityCore
#if os(iOS)
import UIKit
#endif
@testable import TotalityMail

@MainActor
@Suite("Stage 4 — Reading, writing and Mail settings")
struct MailReadingWritingSettingsTests {
    private func sample(_ page: String) -> MailModel {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        model.applyDebugListPage(page)
        return model
    }

    @Test func samplePagesAreConsumedOnce() {
        for page in ["read", "write", "settings"] {
            let model = sample(page)
            #expect(model.debugDestination?.rawValue == page)
            model.debugDestination = nil
            model.applyDebugListPage(page)
            #expect(model.debugDestination == nil)
        }
    }

    @Test func pushedReaderHidesInboxNavigationUntilBack() throws {
        let model = sample("read")
        let id = try #require(model.conversations.first?.id)
        let reader = MailConversationView(
            id: id, model: model, revealedMessage: .constant(nil), isPushed: true,
            onOpenLink: { _ in }, onWrite: { _ in }, onClose: {}
        )
        #expect(model.showsInboxControls)
        reader.setReaderVisible(true)
        #expect(!model.showsInboxControls)
        reader.setReaderVisible(false)
        #expect(model.showsInboxControls)
    }

    @Test func permitReaderActions() async throws {
        let model = sample("read")
        let thread = try #require(model.conversations.first)
        #expect(thread.subject == "Permit approved" && thread.messages.count == 1)
        let message = thread.latest
        await model.markRead(thread)
        #expect(model.listedConversation(thread.id)?.isUnread == false)
        guard case .html(let html, _) = message.body else {
            Issue.record("Expected the permit with remote images")
            return
        }
        #expect(MailHTML.pictureTitle(html) == "2 pictures not loaded")
        #expect(MailHTML.pictureTitle("<img src='data:image/png;base64,AA'><IMG SRC='https://example.invalid/a'>") == "1 picture not loaded")
        #expect(MailHTML.pictureTitle("<div style='background:url(https://example.invalid/a)'>") == "Pictures not loaded")
        let pdf = try #require(message.attachments.first)
        let bytes = await model.data(of: pdf)
        let data = try #require(bytes)
        #expect(data.count == 212_000)
        #expect(PDFDocument(data: data)?.pageCount == 4)
        let calendarAttachment = message.attachments.first { $0.isCalendarInvite }
        let invite = try #require(calendarAttachment)
        let event = await model.calendarInviteData(invite)
        #expect(String(decoding: event ?? Data(), as: UTF8.self).contains("DTSTART;VALUE=DATE:20261226"))
        for all in [false, true] {
            let reply = MailComposer.reply(to: message, all: all, in: model)
            #expect(reply.draft.recipients.map(\.key) == [message.from.key])
        }
        let forward = await MailComposer.forward(message, in: model)
        #expect(forward.draft.recipients.isEmpty)
        #expect(forward.draft.attachments.map(\.name) == message.attachments.map(\.name))
        await model.perform(.archive, on: [thread])
        #expect(model.listedConversation(thread.id) == nil)
        await model.undoLast()
        #expect(model.listedConversation(thread.id) != nil)
    }

    @Test func globalPicturesRequireProofAndStayOutOfSpam() async throws {
        let model = sample("settings")
        let old = Data(#"{"folders":[],"blockedSenders":[],"alwaysLoadImages":[]}"#.utf8)
        let legacy = try JSONDecoder().decode(MailSettings.self, from: old)
        #expect(!legacy.alwaysLoadPictures)
        let permit = try #require(model.conversations.first?.latest)
        #expect(!model.mailbox.loadsImages(for: permit))
        var once = MailPictureConsent()
        once.loadOnce(permit)
        #expect(once.allows(permit, in: model.mailbox))
        let other = try #require(model.conversations.last?.latest)
        #expect(!once.allows(other, in: model.mailbox))
        #expect(!MailPictureConsent().allows(permit, in: model.mailbox))
        await model.setAlwaysLoadPictures(true)
        let data = try JSONEncoder().encode(model.mailbox.settings)
        let box = Mailbox(settings: try JSONDecoder().decode(MailSettings.self, from: data))
        #expect(box.loadsImages(for: permit))
        #expect(!box.loadsImages(for: permit.travelled(.outside, proof: .unproved)))
        var spam = permit
        spam.marks.folder = .spam
        #expect(!box.loadsImages(for: spam))
        await model.setAlwaysLoadPictures(false)
        #expect(!model.mailbox.loadsImages(for: permit))
        await model.alwaysLoadImages(from: permit.from)
        #expect(model.mailbox.loadsImages(for: permit))
        #expect(!model.mailbox.loadsImages(for: spam))
    }

    #if os(iOS)
    @Test func formatBarChangesSelectedTextInTheDraft() {
        let composer = sample("write").sampleComposer()
        let editor = MailTextCoordinator()
        let view = UITextView()
        editor.view = view
        editor.changed = { composer.draft.body = $0 }
        view.text = "Food"
        view.selectedRange = NSRange(location: 0, length: 4)
        editor.apply(.bold, words: editor.selection)
        #expect(composer.draft.body == "**Food**")
        view.selectedRange = NSRange(location: 0, length: 8)
        editor.apply(.bullets, words: editor.selection)
        #expect(composer.draft.body == "- **Food**")
    }
    #endif

    @Test func cabinDraftFollowsSenderAndCopies() async throws {
        let model = sample("write")
        let writer = model.sampleComposer()
        #expect(writer.draft.subject == "Cabin dates")
        #expect(writer.draft.to.first?.displayName == "Priya Nair")
        #expect(writer.draft.body.contains("- **Food** for two dinners"))
        #expect(writer.routeSummary == "Sealed. Only you and Priya can read it")
        writer.typed[.bcc] = "jo@usetotality.com"
        #expect(writer.routeSummary == "Sealed on your device before sending")
        writer.typed[.bcc] = "jo@example.com"
        #expect(writer.routeSummary == "Outside copies can be read by mail services")
        writer.typed[.bcc] = ""
        let gmail = try #require(writer.senders.first)
        await model.setSignature("Studio", for: gmail)
        writer.send(from: gmail)
        #expect(writer.routeSummary == "Gmail can read this")
        #expect(writer.draft.body.hasSuffix("Studio"))
        writer.send(from: nil)
        #expect(writer.draft.body.hasSuffix("Sent from the trail"))
        await writer.close()
        #expect(writer.draftStatus == "Draft saved")
        #expect(model.mailbox.drafts.first == writer.draft)
        await writer.discard()
        #expect(model.mailbox.drafts.isEmpty)
    }

    @Test func savedChoiceAndSendOutcomesReachSettings() async throws {
        let store = SampleMailStore(now: Date(), pause: .zero)
        let model = MailModel(store: store)
        await model.refresh()
        await model.setAlwaysLoadPictures(true)
        let reopened = MailModel(store: store)
        await reopened.refresh()
        #expect(reopened.mailbox.settings.alwaysLoadPictures)
        let writer = MailComposer(draft: MailDraft(), model: reopened, hold: .zero)
        writer.draft.to = [MailAddress(name: "Test", address: "test_account2@usetotality.com")]
        writer.draft.subject = "Permit"
        await writer.pressSend()
        await writer.waitForSend()
        let sentID = try #require(reopened.lastDeliveryMessageID)
        #expect(reopened.mailbox.messages.contains { $0.id == sentID && $0.marks.folder == .sent })
        #expect(reopened.lastDelivery.map(\.detail) == ["Delivered to Test"])
    }

    @MainActor private final class SharedBlocks: BlockList {
        var people = ["test_account2"]
        func names() async throws -> [String] { people }
        func unblock(_ name: String) async throws { people.removeAll { $0 == name } }
        func block(_ name: String, by account: String) async throws { people.append(name) }
        func extendFromMessages(_ name: String, by account: String) async throws { people.append(name) }
    }

    @Test func blockedSheetUnifiesHandlesAndAddresses() async throws {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        await model.refresh()
        let shared = SharedBlocks()
        let blocks = MailBlocks(model: model, shared: shared)
        model.mailbox.settings.blockedSenders = ["test_account2@usetotality.com", "offers@example.com"]
        let names = try await blocks.names()
        #expect(names == ["offers@example.com", "test_account2"])
        try await blocks.unblock("test_account2")
        #expect(shared.people.isEmpty)
        #expect(model.mailbox.settings.blockedSenders == ["offers@example.com"])
    }

    @Test func settingsBlocksAndDeliveryEvidence() async throws {
        let model = sample("settings")
        #expect(model.mailbox.outsideAccounts.count == 2)
        let blocks = MailBlocks(model: model, shared: nil)
        let before = try await blocks.names()
        #expect(before.count == 2)
        try await blocks.unblock("news@example.com")
        let after = try await blocks.names()
        #expect(after == ["offers@example.com"])
        #expect(model.lastDelivery.map(\.detail) == ["Delivered to Priya", "Not sent: no such address"])
        let sent = try #require(model.mailbox.messages.first { $0.marks.folder == .sent })
        #expect(MailDeliveryRow(message: sent).detail == "No reply yet")
        let recipient = try #require(sent.to.first)
        for outcome in [MailSendResult.Outcome.mayHaveSent, .sentOutside] {
            let row = MailDeliveryRow(subject: sent.subject, recipient: .init(address: recipient, outcome: outcome))
            #expect(row.detail == "No reply yet" && row.status == .waiting)
        }
        let refusal = MailDeliveryRow(subject: sent.subject, recipient: .init(address: recipient, outcome: .refused))
        #expect(refusal.status == .failed && refusal.detail == MailWording.outcome(.refused))
    }
}
#endif
