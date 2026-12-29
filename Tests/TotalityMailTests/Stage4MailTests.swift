import Foundation
import Testing
@testable import TotalityMail

@Suite("Stage 4 — Mail")
struct Stage4MailTests {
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
}
