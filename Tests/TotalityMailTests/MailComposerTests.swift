import TotalityUI
import Foundation
import Testing
import TotalityCore
@testable import TotalityMail

/// A store that counts what reached it, and sends however it's told to.
private actor CountingStore: MailStore {
    var mailbox: Mailbox
    var answer: Result<MailSendResult, MailStoreError>?
    private(set) var sends: [MailDraft] = []
    private(set) var saves: [MailDraft] = []
    private(set) var discards: [UUID] = []
    private(set) var settings: [MailSettings] = []

    init(_ mailbox: Mailbox) { self.mailbox = mailbox }

    func set(answer: Result<MailSendResult, MailStoreError>) { self.answer = answer }

    func open(progress: @escaping @Sendable (MailDownload) -> Void) async throws -> MailOpening {
        MailOpening(mailbox: mailbox)
    }

    func save(_ marks: [UUID: MailMarks]) async throws {}
    func save(_ settings: MailSettings) async throws {
        self.settings.append(settings)
        mailbox.settings = settings
    }
    func erase(_ messages: Set<UUID>) async throws {}
    func data(of attachment: UUID) async throws -> Data { Data("trail map".utf8) }

    func save(_ draft: MailDraft) async throws {
        saves.append(draft)
        mailbox.drafts.removeAll { $0.id == draft.id }
        mailbox.drafts.insert(draft, at: 0)
    }

    func discard(draft: UUID) async throws {
        discards.append(draft)
        mailbox.drafts.removeAll { $0.id == draft }
    }

    func send(_ draft: MailDraft) async throws -> MailSendResult {
        sends.append(draft)
        switch answer {
        case .failure(let error): throw error
        case .success(let result):
            mailbox.drafts.removeAll { $0.id == draft.id }
            if let remaining = result.remaining { mailbox.drafts.insert(remaining, at: 0) }
            return result
        case nil:
            mailbox.drafts.removeAll { $0.id == draft.id }
            let everyone = draft.recipients.map { MailSendResult.Recipient(address: $0, outcome: .delivered) }
            return MailSendResult(recipients: everyone, sent: UUID(), keptCopy: true, remaining: nil)
        }
    }
}

@MainActor
@Suite struct MailComposerTests {
    private let me = MailAddress(name: "McKay", address: "mckay@usetotality.com")
    private let dana = MailAddress(name: "Dana Whitfield", address: "dana@usetotality.com")
    private let sam = MailAddress(name: "Sam Ortiz", address: "sam@ortizbuilds.example")
    private let date = Date(timeIntervalSince1970: 1_793_870_000)

    @Test func readerPickerOnlyReadsBytesOnAttachAndRefusesOversizedFiles() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let source = ReaderAttachmentStub()
        model.readerAttachments = source
        let composer = MailComposer(draft: MailDraft(to: [dana], body: "The latest trail notes."), model: model)
        let candidates = await source.mailAttachments()
        #expect(candidates.count == 2)
        #expect(await source.copies.isEmpty)
        #expect(composer.draft.attachments.isEmpty)
        await #expect(throws: CancellationError.self) {
            try await composer.attachFromReader(candidates[0], stillSelected: { false })
        }
        await #expect(throws: ReaderAttachmentError.tooLarge) { try await composer.attachFromReader(candidates[1]) }
        #expect(await source.copies.isEmpty)
        try await composer.attachFromReader(candidates[0])
        #expect(await source.copies == [candidates[0].id])
        #expect(composer.draft.attachments.map(\.name) == ["Moab trail log.pdf"])
        #expect(composer.draft.attachments.first?.data == Data("%PDF-1.7\nTrail log".utf8))
        #expect(await store.sends.isEmpty)
    }

    @Test("A message can't go out while a file is still being read")
    func sendWaitsForAttachments() async throws {
        let model = await ready(CountingStore(mailbox()))
        let composer = MailComposer(draft: MailDraft(to: [dana], body: "Map attached."), model: model)
        let gate = DispatchSemaphore(value: 0)
        let attaching = Task {
            await composer.attach(name: "map.pdf", mimeType: "application/pdf") { gate.wait(); return Data("map".utf8) }
        }
        while !composer.isAttaching { await Task.yield() }
        #expect(!composer.canSend)
        gate.signal()
        await attaching.value
        #expect(composer.canSend && composer.draft.attachments.map(\.name) == ["map.pdf"])

        await composer.attach(name: "gone.pdf", mimeType: "application/pdf") { nil }
        #expect(composer.canSend && composer.draft.attachments.count == 1)
        #expect(composer.problem == "gone.pdf couldn't be read, so it wasn't attached.")
    }

    @Test func selectedContactFieldsStartAnUnaddressedMailDraft() async {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let copy = "Rowan Vale\nMobile: +1 (801) 555-0148"
        let composer = MailComposer.contactCopy(copy, in: model)
        #expect(composer.draft.body.hasPrefix(copy))
        #expect(composer.draft.recipients.isEmpty && !composer.canSend)
        #expect(composer.phase == .writing)
        #expect(await store.sends.isEmpty)
    }

    private func mailbox() -> Mailbox {
        let trail = UUID()
        return Mailbox(address: me.address, messages: [
            MailMessage(
                conversationID: trail, from: dana, to: [me], subject: "Saturday trailhead plan", date: date.addingTimeInterval(-7_200),
                body: .plain("Are we still on for Saturday?"), route: .betweenAccounts, marks: MailMarks()
            ),
            MailMessage(
                conversationID: trail, from: me, to: [dana], cc: [sam], subject: "Re: Saturday trailhead plan", date: date.addingTimeInterval(-3_600),
                body: .plain("Yes, coffee's on me."), route: .betweenAccounts, marks: MailMarks(folder: .sent)
            ),
            MailMessage(
                conversationID: UUID(), from: MailAddress(name: "Rewards Desk", address: "winner@claim-your-reward.example"), to: [me],
                subject: "You've won", date: date, body: .plain("Claim now."), route: .outside, marks: MailMarks(folder: .spam)
            ),
        ])
    }

    private func ready(_ store: CountingStore) async -> MailModel {
        let model = MailModel(store: store) { date }
        await model.load()
        return model
    }

    @Test func eventDetailsOpenAnEditableDraftWithNoRecipientOrSend() async {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let details = EventEmailDraft(subject: "Moab permits pickup", body: "Moab permits pickup\nMar 14, 2027 · 9:00 AM MDT")
        let composer = MailComposer.eventDetails(details, in: model)
        #expect(composer.draft.subject == details.subject && composer.draft.body == details.body)
        #expect(composer.draft.recipients.isEmpty && composer.draft.attachments.isEmpty && !composer.canSend)
        await composer.close()
        #expect(await store.saves.isEmpty)
        #expect(await store.sends.isEmpty)
        composer.draft.body += "\nMeet at the field station."
        composer.draft.to = [sam]
        #expect(composer.canSend && composer.routeNote?.isSealed == false)
        await composer.autosave()
        #expect(await store.saves.last?.body == composer.draft.body)
        #expect(await store.sends.isEmpty)
    }

    @Test func inviteReadsOnlyFromTheCurrentMailboxAndLeavesReaderAndSendAlone() async {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let invite = MailAttachment(name: "design-review.ICS", mimeType: "application/octet-stream", size: 9)
        let mimeInvite = MailAttachment(name: "invite", mimeType: "text/calendar; method=REQUEST", size: 9)
        let pdf = MailAttachment(name: "trail.pdf", mimeType: "application/pdf", size: 9)
        #expect(invite.isCalendarInvite && mimeInvite.isCalendarInvite && !pdf.isCalendarInvite)
        #expect(invite.preview == nil && mimeInvite.preview == nil && pdf.preview != nil)
        #expect(await model.calendarInviteData(invite) == Data("trail map".utf8))
        #expect(await model.calendarInviteData(pdf) == nil)
        model.retire()
        #expect(await model.calendarInviteData(invite) == nil)
        #expect(await store.sends.isEmpty)
    }

    @Test func emptyEditIsNotDiscard() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer.new(in: model)
        composer.draft.subject = "Camping dates"
        await composer.autosave()
        composer.draft.subject = ""
        await composer.autosave()
        #expect(await store.discards.isEmpty)
        #expect(await store.saves.last == composer.draft)
        #expect(model.mailbox.drafts.first == composer.draft)
    }

    @Test func queuedApprovalExpiresOnSwitchOrEdit() async throws {
        for mode in 0..<3 {
            let store = CountingStore(mailbox())
            let accounts = MailAccountModel { _ in store }
            accounts.use(account: "first")
            let model = accounts.current
            await model.load()
            var draft = MailDraft(to: [dana], subject: "Trip dates")
            draft.from = UUID()
            let composer = MailComposer(draft: draft, model: model, hold: .milliseconds(5))
            await composer.pressSend()
            guard case .holding = composer.phase else { Issue.record("Missing Undo window"); return }
            switch mode {
            case 0:
                accounts.use(account: "second")
                await #expect(throws: MailStoreError.noAccount) { try await model.send(draft) }
            case 1: model.cancelQueuedSends()
            default: composer.draft.subject = "Different dates"
            }
            await composer.waitForSend()
            #expect(await store.sends.isEmpty)
            #expect(await store.discards.isEmpty)
            #expect(composer.phase == .writing)
        }
    }

    @Test func doubleTapSendDuringDraftSaveStartsOnlyOneHold() async throws {
        actor SlowSaveStore: MailStore {
            let mailbox: Mailbox
            var saves: [MailDraft] = []
            var sends: [MailDraft] = []
            private var duringSave: (@MainActor @Sendable () async -> Void)?
            init(_ mailbox: Mailbox) { self.mailbox = mailbox }
            func onFirstSave(_ action: @escaping @MainActor @Sendable () async -> Void) {
                duringSave = action
            }
            func open(progress: @escaping @Sendable (MailDownload) -> Void) async throws -> MailOpening {
                MailOpening(mailbox: mailbox)
            }
            func save(_ marks: [UUID: MailMarks]) async throws {}
            func save(_ settings: MailSettings) async throws {}
            func erase(_ messages: Set<UUID>) async throws {}
            func data(of attachment: UUID) async throws -> Data { Data() }
            func save(_ draft: MailDraft) async throws {
                saves.append(draft)
                let action = duringSave
                duringSave = nil
                await action?()
            }
            func discard(draft: UUID) async throws {}
            func send(_ draft: MailDraft) async throws -> MailSendResult {
                sends.append(draft)
                let everyone = draft.recipients.map { MailSendResult.Recipient(address: $0, outcome: .delivered) }
                return MailSendResult(recipients: everyone, sent: UUID(), keptCopy: true, remaining: nil)
            }
        }
        let store = SlowSaveStore(mailbox())
        let model = MailModel(store: store)
        await model.load()
        let composer = MailComposer(draft: MailDraft(to: [dana], subject: "Second tap"), model: model, hold: .milliseconds(5))
        // Run the second tap while the first press is suspended inside save.
        await store.onFirstSave { await composer.pressSend() }
        await composer.pressSend()
        await composer.waitForSend()
        #expect(await store.saves.count == 1)
        #expect(await store.sends.count == 1)

        // Editing uncommitted typed recipient text during a slow save must abort queuing rather than dropping it.
        let store2 = SlowSaveStore(mailbox())
        let model2 = MailModel(store: store2)
        await model2.load()
        let composer2 = MailComposer(draft: MailDraft(to: [dana], subject: "With extra recipient"), model: model2, hold: .milliseconds(5))
        let extraAddress = sam.address
        await store2.onFirstSave { composer2.typed[.to] = extraAddress }
        await composer2.pressSend()
        #expect(await store2.saves.count == 1)
        #expect(composer2.typed[.to] == extraAddress)
        await composer2.waitForSend()
        #expect(await store2.sends.isEmpty)
        #expect(composer2.phase == .writing)
    }

    // MARK: Undo

    @Test("Undo inside the window stops the send, and nothing reaches the store")
    func undoCancelsTheSend() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer(draft: MailDraft(to: [dana], subject: "Lost Lake", body: "7:30 at the trailhead."), model: model, hold: .seconds(60))

        await composer.pressSend()
        guard case .holding = composer.phase else {
            Issue.record("Expected the Undo window, got \(composer.phase)")
            return
        }
        composer.undoSend()
        await composer.waitForSend()

        #expect(composer.phase == .writing)
        #expect(await store.sends.isEmpty)
        // Pressing saved it, so a quit inside the window can't lose it.
        #expect(model.mailbox.drafts.map(\.body) == ["7:30 at the trailhead."])
    }

    @Test("Once the window passes it sends, and the draft is gone")
    func sendsAfterTheWindow() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let draft = MailDraft(to: [dana], subject: "Lost Lake", body: "7:30 at the trailhead.")
        let composer = MailComposer(draft: draft, model: model, hold: .zero)

        await composer.pressSend()
        await composer.waitForSend()

        #expect(await store.sends.map(\.id) == [draft.id])
        guard case .finished(let result) = composer.phase else {
            Issue.record("Expected it to finish, got \(composer.phase)")
            return
        }
        #expect(result.deliveredToEveryone)
        #expect(model.mailbox.drafts.isEmpty)
    }

    @Test("Mail uses C4 5s Undo for actions and MAIL-20 10s default Undo Send")
    func oneUndoTime() {
        #expect(MailTiming.undo == .seconds(5))
        #expect(MailTiming.undoSend == .seconds(10))
    }

    // MARK: When it doesn't send

    @Test("A send that can't start keeps the draft with its words, and says why")
    func failedSendKeepsTheDraft() async throws {
        let store = CountingStore(mailbox())
        await store.set(answer: .failure(.offline))
        let model = await ready(store)
        let draft = MailDraft(to: [dana], subject: "Lost Lake", body: "7:30 at the trailhead.")
        let composer = MailComposer(draft: draft, model: model, hold: .zero)

        await composer.pressSend()
        await composer.waitForSend()

        #expect(composer.phase == .writing)
        #expect(composer.problem == MailWording.notSent(MailStoreError.offline))
        #expect(composer.draft == draft)
        #expect(model.mailbox.drafts == [draft])
        #expect(await store.mailbox.drafts == [draft])
    }

    @Test("Nobody reached: it stays a draft with everything written, and each person's reason is there")
    func nobodyReachedKeepsTheDraft() async throws {
        let store = CountingStore(mailbox())
        let draft = MailDraft(to: [dana, sam], subject: "Lost Lake", body: "7:30 at the trailhead.")
        let result = MailSendResult(
            recipients: [.init(address: dana, outcome: .offline), .init(address: sam, outcome: .outsideNotYet)],
            sent: nil, keptCopy: false, remaining: draft
        )
        await store.set(answer: .success(result))
        let model = await ready(store)
        let composer = MailComposer(draft: draft, model: model, hold: .zero)

        await composer.pressSend()
        await composer.waitForSend()

        #expect(composer.phase == .finished(result))
        #expect(model.mailbox.drafts == [draft])
        composer.keepWriting()
        #expect(composer.phase == .writing)
        #expect(composer.draft.body == "7:30 at the trailhead.")
        #expect(MailWording.outcome(.outsideNotYet).contains("Sending outside Totality isn't on yet"))
    }

    @Test("Some reached: the outside address stays on the draft, and the words stay too")
    func partialKeepsTheRest() async throws {
        let store = CountingStore(mailbox())
        let draft = MailDraft(to: [dana, sam], subject: "Lost Lake", body: "7:30 at the trailhead.")
        var rest = draft
        rest.to = [sam]
        await store.set(answer: .success(MailSendResult(
            recipients: [.init(address: dana, outcome: .delivered), .init(address: sam, outcome: .outsideNotYet)],
            sent: UUID(), keptCopy: true, remaining: rest
        )))
        let model = await ready(store)
        let composer = MailComposer(draft: draft, model: model, hold: .zero)

        await composer.pressSend()
        await composer.waitForSend()

        #expect(composer.draft == rest)
        #expect(model.mailbox.drafts == [rest])
        // A later autosave has nothing new to write, so it can't put Dana back.
        await composer.autosave()
        #expect(await store.saves.last == draft)
    }

    @Test("Only outside addresses goes through the window and sends, like any message")
    func onlyOutside() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer(draft: MailDraft(to: [sam], subject: "Deck", body: "Plans attached."), model: model, hold: .zero)
        #expect(composer.routeNote?.text == MailWording.outsideSending)
        #expect(composer.routeNote?.isSealed == false)
        await composer.pressSend()
        await composer.waitForSend()
        #expect(composer.problem == nil)
        #expect(await store.sends.count == 1)
    }

    @Test("Something that isn't an address is caught before the window")
    func notAnAddress() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer(draft: MailDraft(subject: "Lost Lake", body: "7:30."), model: model, hold: .zero)
        composer.typed[.to] = "dana@usetotality.com, dana at home"
        await composer.pressSend()
        #expect(composer.phase == .writing)
        #expect(composer.problem?.contains("isn't an email address") == true)
        #expect(await store.sends.isEmpty)
    }

    // MARK: Suggestions

    @Test("Suggestions come only from mail on this device, never Spam or the person themselves")
    func suggestionsFromTheMailbox() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer.new(in: model)

        composer.typed[.to] = "da"
        #expect(composer.suggestions(for: .to) == [dana])
        composer.typed[.to] = "Whit"
        #expect(composer.suggestions(for: .to) == [dana])
        composer.typed[.to] = "sam"
        #expect(composer.suggestions(for: .to) == [sam])
        composer.typed[.to] = "priya"
        #expect(composer.suggestions(for: .to).isEmpty)
        composer.typed[.to] = "winner"
        #expect(composer.suggestions(for: .to).isEmpty)
        composer.typed[.to] = "mck"
        #expect(composer.suggestions(for: .to).isEmpty)

        composer.choose(dana, for: .to)
        composer.typed[.cc] = "da"
        #expect(composer.suggestions(for: .cc).isEmpty)
        // Typing asked nothing of the store.
        #expect(await store.saves.isEmpty)
        #expect(await store.sends.isEmpty)
    }

    @Test("Typed addresses become chips at a comma, with names kept")
    func typedAddresses() async throws {
        let model = await ready(CountingStore(mailbox()))
        let composer = MailComposer.new(in: model)
        composer.typed[.to] = "Dana Whitfield <dana@usetotality.com>,"
        composer.typing(in: .to)
        #expect(composer.draft.to == [dana])
        #expect(composer.typed[.to] == "")
        composer.typed[.cc] = "dana@usetotality.com"
        composer.commit(.cc)
        #expect(composer.draft.cc.isEmpty)
    }

    // MARK: Drafts and signature

    @Test func reminderResumesTheNamedDraftOnlyOnce() async throws {
        let model = await ready(CountingStore(mailbox()))
        let wanted = MailDraft(subject: "Cabin dates", body: "Friday works.")
        let saved = await model.saveForReminder(wanted)
        #expect(saved)
        await model.save(MailDraft(subject: "Other plans"))
        let target = NotificationTarget(module: .mail, kind: "draft", item: wanted.id.uuidString)
        let result = await model.open(target, request: UUID())
        guard case .opened = result else { Issue.record("Draft alert did not open"); return }
        #expect(model.takeRequestedDraft()?.draft == wanted)
        #expect(model.takeRequestedDraft() == nil)
    }

    @Test func switchingFromReplacesOnlyGeneratedSignatures() async throws {
        var box = mailbox()
        let sender = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "test_account2@example.com")
        box.senders = [sender]
        let model = await ready(CountingStore(box))
        await model.setSignature("Dana")
        await model.setSignature("Dana at work", for: sender)
        let composer = MailComposer.new(in: model)
        composer.draft.body = "See you Friday" + composer.draft.body
        composer.send(from: sender)
        #expect(composer.fromAddress == sender.address)
        #expect(composer.draft.body == "See you Friday\n\n-- \nDana at work")
        let saved = try JSONDecoder().decode(MailDraft.self, from: JSONEncoder().encode(composer.draft))
        let reopened = MailComposer.resume(saved, in: model)
        reopened.send(from: nil)
        #expect(reopened.draft.body == "See you Friday\n\n-- \nDana")
        reopened.draft.body += " Whitfield"
        reopened.send(from: sender)
        #expect(reopened.draft.body == "See you Friday\n\n-- \nDana Whitfield")
    }

    /// Item 12.
    @Test func anAddressWithNoSignatureUsesTheUsualOneUntilItsCleared() async throws {
        var box = mailbox()
        let sender = OutsideAccountLabel(id: UUID(), provider: .icloud, address: "Test_Account2@example.com")
        box.senders = [sender]
        let store = CountingStore(box)
        let model = await ready(store)
        await model.setSignature("Dana")
        func body() -> String {
            let composer = MailComposer.new(in: model)
            composer.send(from: sender)
            return composer.draft.body
        }
        #expect(body() == "\n\n-- \nDana")
        await model.setSignature("", for: sender)
        #expect(!body().contains("Dana"))
        // Still empty once saved and opened again, and after the usual one changes.
        let kept = try #require(await store.settings.last)
        let opened = try JSONDecoder().decode(MailSettings.self, from: JSONEncoder().encode(kept))
        #expect(opened.signature(for: sender) == "")
        await model.setSignature("Dana Whitfield")
        #expect(!body().contains("Dana"))
    }

    @Test("A new message's signature alone isn't saved, and a change is, once")
    func autosaveOnlyChanges() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        await model.setSignature("McKay\nSent from Totality")
        let composer = MailComposer.new(in: model)
        #expect(composer.draft.body == "\n\n-- \nMcKay\nSent from Totality")

        await composer.autosave()
        #expect(await store.saves.isEmpty)

        composer.draft.subject = "Lost Lake"
        await composer.autosave()
        await composer.autosave()
        #expect(await store.saves.map(\.subject) == ["Lost Lake"])
        #expect(await store.settings.last?.signature == "McKay\nSent from Totality")
    }

    @Test("The signature sits above a reply's quote")
    func signatureAboveTheQuote() async throws {
        let model = await ready(CountingStore(mailbox()))
        await model.setSignature("McKay")
        let original = model.mailbox.messages[0]
        let composer = MailComposer.reply(to: original, all: false, in: model)
        #expect(composer.draft.to == [dana])
        #expect(composer.draft.body.hasPrefix("\n\n-- \nMcKay\n\nOn "))
    }

    @Test("Discard with Undo keeps the draft until the Undo is over")
    func discardWithUndo() async {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        model.use(HeldDeletions("test.draft.\(UUID())", wait: .seconds(60)), HeldDeletions("test.folder.\(UUID())", wait: .seconds(60)))
        let composer = MailComposer(draft: MailDraft(to: [dana], subject: "Lost Lake", body: "7:30."), model: model)
        await composer.discardWithUndo()
        #expect(composer.phase == .discarded)
        #expect(model.shownDrafts.isEmpty)
        #expect(await store.discards.isEmpty)
        model.heldDrafts.undo()
        #expect(model.shownDrafts.map(\.body) == ["7:30."])
        model.discardWithUndo(composer.draft)
        await model.heldDrafts.finish()
        #expect(model.mailbox.drafts.isEmpty)
        #expect(await store.discards == [composer.draft.id])
    }

    @Test("A removed folder stays whole until the Undo is over")
    func folderWithUndo() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        model.use(HeldDeletions("test.draft.\(UUID())", wait: .seconds(60)), HeldDeletions("test.folder.\(UUID())", wait: .seconds(60)))
        await model.addFolder(named: "Trips")
        let folder = try #require(model.mailbox.settings.folders.first)
        model.removeWithUndo(folder)
        #expect(!model.isShown(.own(folder.id)))
        #expect(model.mailbox.settings.folders == [folder])
        model.heldFolders.undo()
        #expect(model.isShown(.own(folder.id)))
        model.removeWithUndo(folder)
        await model.heldFolders.finish()
        #expect(model.mailbox.settings.folders.isEmpty)
    }

    @Test("Discard removes the draft through the model")
    func discard() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer(draft: MailDraft(to: [dana], subject: "Lost Lake", body: "7:30."), model: model)
        composer.draft.body = "7:30 at the trailhead."
        await composer.autosave()
        #expect(model.mailbox.drafts.count == 1)
        await composer.discard()
        #expect(composer.phase == .discarded)
        #expect(model.mailbox.drafts.isEmpty)
        #expect(await store.discards == [composer.draft.id])
    }

    @Test func uncommittedToCcAndBccDriveTheLabelBudgetAndSendTogether() async throws {
        let store = CountingStore(mailbox())
        let model = await ready(store)
        let composer = MailComposer(draft: MailDraft(to: [dana]), model: model, hold: .zero)
        let item = try #require(await ReaderAttachmentStub().mailAttachments().first)
        let sealedBudget = composer.readerAttachmentBudget(item)
        composer.typed[.to] = "Mara Quinn <mara@usetotality.com>"
        composer.typed[.cc] = "DANA@usetotality.com, rowan@usetotality.com"
        #expect(composer.routeNote?.isSealed == true)
        composer.typed[.bcc] = sam.address
        #expect(composer.routeNote?.text == MailWording.mixedSending)
        #expect(composer.routeNote?.isSealed == false)
        let budget = composer.readerAttachmentBudget(item)
        #expect(budget < sealedBudget)

        await composer.pressSend()
        await composer.waitForSend()

        let sent = try #require(await store.sends.first)
        #expect(sent.to.map(\.key) == [dana.key, "mara@usetotality.com"])
        #expect(sent.cc.map(\.key) == ["rowan@usetotality.com"])
        #expect(sent.bcc.map(\.key) == [sam.key])
        #expect(budget == MailWriter.attachmentBudget(in: sent, fromAddress: me.address, name: item.filename, mimeType: item.mimeType))
    }

    @Test("Settings saved before signatures existed still open")
    func oldSettingsDecode() throws {
        let old = Data(#"{"folders":[],"blockedSenders":[],"alwaysLoadImages":["dana@usetotality.com"]}"#.utf8)
        let settings = try JSONDecoder().decode(MailSettings.self, from: old)
        #expect(settings.signature == "")
        #expect(settings.alwaysLoadImages == ["dana@usetotality.com"])
    }

    @Test("Mail between accounts says it's sealed, never end-to-end encrypted")
    func honestLabels() async throws {
        let model = await ready(CountingStore(mailbox()))
        let composer = MailComposer(draft: MailDraft(to: [dana]), model: model)
        #expect(composer.routeNote?.text == "Sealed by your device. Totality's servers can't read it.")
        #expect(composer.routeNote?.isSealed == true)
        composer.add(sam, to: .cc)
        #expect(composer.routeNote?.text == MailWording.mixedSending)
        #expect(composer.routeNote?.isSealed == false)
        #expect(MailWording.outsideSending.contains("isn't end-to-end encrypted"))
        #expect(MailWording.outsideSending.contains("Cloudflare's log"))
        #expect(MailWording.mixedSending.contains("isn't end-to-end encrypted"))
        for outcome: MailSendResult.Outcome in [.delivered, .noSuchAddress, .outsideNotYet, .notAnAddress, .recipientFull, .tooBig, .offline, .failed,
                                                .keyChanged, .sentOutside, .newAccount, .dailyLimit, .monthLimit, .busy, .refused, .mayHaveSent] {
            #expect(!MailWording.outcome(outcome).localizedCaseInsensitiveContains("end-to-end"))
        }
    }
}

private actor ReaderAttachmentStub: ReaderAttachmentSource {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.note, .file]
    private(set) var copies: [UUID] = []
    let items = [
        ReaderAttachmentStub.item("Moab trail log.pdf", kind: .note, bytes: 14_000),
        ReaderAttachmentStub.item("Topo map full.pdf", kind: .file, bytes: 24_000_000),
    ]

    func mailAttachments() -> [ReaderAttachment] { items }

    func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) throws -> Data {
        copies.append(item.id)
        return Data("%PDF-1.7\nTrail log".utf8)
    }

    func copy(_ item: ReaderAttachment) throws -> URL { throw ReaderAttachmentError.missing }

    private static func item(_ name: String, kind: ContentKind, bytes: Int) -> ReaderAttachment {
        let id = UUID()
        let ref = ContentRef(module: .reader, kind: kind, id: id, keyRef: .crk(objectID: id), preview: .init(title: name))
        return ReaderAttachment(ref: ref, filename: name, mimeType: "application/pdf", detail: "PDF", byteCount: bytes)
    }
}
