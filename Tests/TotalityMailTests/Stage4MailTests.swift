import Foundation
import Testing
@testable import TotalityMail

@Suite("Stage 4 — Mail")
struct Stage4MailTests {
    #if DEBUG
    @MainActor @Test func populatedInboxUsesRealFilters() async throws {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        model.applyDebugSample()
        #expect(model.conversations.count == 5)
        let repair = try #require(model.gmailRepairs.first)
        model.accountFilter = .outside(repair.id)
        #expect(model.conversations.count == 3)
        model.accountFilter = .all
        await model.reconnectGmail(repair.id) { _, _ in
            Issue.record("Samples must never open Google sign-in")
            throw CancellationError()
        }
        #expect(model.gmailRepairs.isEmpty)
        #expect(model.conversations.count == 5)
        model.toggleInboxFilter(.unread)
        #expect(model.conversations.count == 3)
        #expect(model.conversations.contains { $0.messages.first?.subject == "Winter on the Wasatch front" })
    }
    #endif

    @MainActor @Test func formattedDraftSurvivesReopeningAndMixedDelivery() throws {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        let composer = MailComposer.new(in: model)
        composer.draft.to = [MailAddress(address: "test_account2@usetotality.com")]
        let url = try #require(MailStyle.address("example.com/map?day=1&route=2"))
        #expect(MailStyle.address("javascript://example.com") == nil)
        composer.draft.body = [
            MailStyle.bullets.marked(MailStyle.bold.marked("Food") + "\nWhose car"),
            MailStyle.italic.marked("Friday"),
            MailStyle.link.marked("Map", address: url),
            MailStyle.quote.marked("Pack <layers>")
        ].joined(separator: "\n")
        let bytes = Data("Cabin directions".utf8)
        composer.draft.attachments = [.init(name: "Directions.txt", mimeType: "text/plain", data: bytes)]
        let resumed = MailComposer.resume(composer.prospectiveDraft, in: model)
        let raw = MailWriter.write(resumed.prospectiveDraft, from: "test_account1", message: UUID(), date: Date())
        let parsed = MailParser.parseMessage(raw, id: UUID(), received: Date(), marks: MailMarks())
        guard case .html(let html, let fallback) = parsed.message.body else {
            Issue.record("Expected an HTML alternative with a plain fallback")
            return
        }
        #expect(html.contains("<li><strong>Food</strong></li>"))
        #expect(html.contains("<em>Friday</em>"))
        #expect(html.contains("day=1&amp;route=2"))
        #expect(html.contains("<blockquote>Pack &lt;layers&gt;</blockquote>"))
        #expect(fallback.contains("Whose car"))
        #expect(fallback.contains(url))
        #expect(parsed.attachments.count == 1)
        #expect(parsed.attachments.values.first == bytes)
    }

    @Test func italicAloneAndUnsafeLinks() {
        #expect(MailHTMLWriter.render(MailStyle.italic.marked("Friday"))?.contains("<em>Friday</em>") == true)
        #expect(MailHTMLWriter.render("[Map](javascript:alert)")?.contains("<a ") == false)
        #expect(MailHTMLWriter.render("[Map](https://example.com/*path*)")?.contains("href=\"https://example.com/*path*\"") == true)
    }

    @MainActor @Test func inboxPillsFilterTheDisplayedConversations() async throws {
        let now = Date(timeIntervalSince1970: 1_794_000_000)
        let model = MailModel(store: SampleMailStore(now: now, pause: .zero), now: { now })
        await model.load()
        let all = model.conversations
        let first = try #require(all.first)
        model.beginSelecting(first)
        model.toggleInboxFilter(.unread)
        #expect(!model.isSelecting)
        #expect(model.conversations == all.filter(\.isUnread))
        model.toggleInboxFilter(.starred)
        #expect(model.conversations == all.filter { $0.isUnread && $0.isStarred })
        model.toggleInboxFilter(.unread)
        #expect(model.conversations == all.filter(\.isStarred))
        model.toggleInboxFilter(.starred)
        #expect(model.conversations == all)
        model.toggleInboxFilter(.file)
        #expect(model.conversations == all.filter(\.hasAttachments))
        model.place = .folder(.sent)
        #expect(model.inboxFilters.isEmpty)
        model.place = .inbox
        #expect(model.conversations == all)
    }

    @MainActor @Test func accountPillNamesTheSelectedMailbox() {
        let model = MailModel(store: SampleMailStore(now: Date(), pause: .zero))
        let first = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "studio@example.com")
        let second = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "books@example.com")
        model.mailbox.outsideAccounts = [first, second]
        let chips = MailAccountChips(model: model)
        #expect(chips.accountName(model.mailbox.outsideAccounts) == "All accounts")
        model.accountFilter = .outside(second.id)
        #expect(chips.accountName(model.mailbox.outsideAccounts) == second.address)
        model.mailbox.outsideAccounts = [first]
        #expect(chips.accountName(model.mailbox.outsideAccounts) == "All accounts")
    }

    @Test("MAIL-20 undo send delay defaults to 10s and persists 5/10/20s")
    func undoSendDelaySettings() {
        let suite = "stage4-mail-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MailUndoSendDelay.current(defaults) == .ten)
        #expect(MailTiming.undoSend == .seconds(10))
        #expect(MailTiming.undo == .seconds(5))

        MailUndoSendDelay.save(.five, defaults)
        #expect(MailUndoSendDelay.current(defaults) == .five)

        MailUndoSendDelay.save(.twenty, defaults)
        #expect(MailUndoSendDelay.current(defaults) == .twenty)
        #expect(MailUndoSendDelay.twenty.duration == .seconds(20))
    }

    @Test("MAIL-08 / GAP-17 emits multipart/alternative HTML with plain fallback and escapes scripts")
    func formattedEmailHTMLFallback() {
        let draft = MailDraft(
            to: [MailAddress(address: "priya@usetotality.com")],
            subject: "Cabin dates",
            body: "The 14th works:\n- **Food** for dinner\n- [Trail map](https://example.com/map)\n<script>alert(1)</script>"
        )
        let data = MailWriter.write(draft, from: "test_account1", message: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("multipart/alternative"))
        #expect(text.contains("Content-Type: text/plain; charset=utf-8"))
        #expect(text.contains("Content-Type: text/html; charset=utf-8"))
        #expect(text.contains("<strong>Food</strong>"))
        #expect(text.contains("<ul>"))
        #expect(text.contains("&lt;script&gt;"))
        #expect(!text.contains("<script>"))
        #expect(text.contains("href=3D\"https://example.com/map\""))
    }

    @Test("MAIL-08 keeps unformatted emails as single-part plain text")
    func plainEmailStaysSinglePart() {
        let draft = MailDraft(
            to: [MailAddress(address: "priya@usetotality.com")],
            subject: "Quick note",
            body: "See you at 7."
        )
        let data = MailWriter.write(draft, from: "test_account1", message: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("multipart/alternative"))
        #expect(text.contains("Content-Type: text/plain; charset=utf-8"))
    }
}
