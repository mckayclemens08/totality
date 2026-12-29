import Foundation
import Testing
import TotalityCore
@testable import TotalityMail

/// A store that remembers what reached it, and can pretend the device is offline.
private actor FakeStore: MailStore {
    var mailbox: Mailbox
    var failure: MailStoreError?
    var isOffline = false
    private(set) var saved: [[UUID: MailMarks]] = []
    private(set) var savedSettings: [MailSettings] = []
    private(set) var erased: [Set<UUID>] = []

    init(_ mailbox: Mailbox, failure: MailStoreError? = nil) {
        self.mailbox = mailbox
        self.failure = failure
    }

    func set(offline: Bool) { isOffline = offline }
    func set(failure: MailStoreError?) { self.failure = failure }

    func open(progress: @escaping @Sendable (MailDownload) -> Void) async throws -> MailOpening {
        if let failure { throw failure }
        return MailOpening(mailbox: mailbox, isOffline: isOffline)
    }

    func save(_ marks: [UUID: MailMarks]) async throws {
        if isOffline { throw MailStoreError.offline }
        saved.append(marks)
    }

    func save(_ settings: MailSettings) async throws {
        if isOffline { throw MailStoreError.offline }
        savedSettings.append(settings)
    }

    func erase(_ messages: Set<UUID>) async throws {
        if isOffline { throw MailStoreError.offline }
        erased.append(messages)
    }

    func cached() async -> Mailbox? { failure == nil ? mailbox : nil }
    func data(of attachment: UUID) async throws -> Data {
        if let failure { throw failure }
        return Data()
    }
    func save(_ draft: MailDraft) async throws {}
    func discard(draft: UUID) async throws {}
    func send(_ draft: MailDraft) async throws -> MailSendResult {
        MailSendResult(recipients: [], sent: nil, keptCopy: false, remaining: nil)
    }
}

private actor FakeReader: ContentReceiver {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.file]
    private(set) var files: [String] = []
    private var copies: [UUID: ContentRef] = [:]

    func attachable() async throws -> [ContentRef] { [] }
    func current(_ ref: ContentRef) async throws -> ContentRef? { copies[ref.id] }
    func trash(_ ref: ContentRef) { copies[ref.id] = nil }
    func receive(noteTitled title: String, body: String) async throws -> ContentRef { try ref(title) }
    func receive(file data: Data, named filename: String) async throws -> ContentRef {
        files.append(filename)
        let copy = try ref(filename)
        copies[copy.id] = copy
        return copy
    }

    private func ref(_ title: String) throws -> ContentRef {
        ContentRef(module: .reader, kind: .file, id: UUID(), keyRef: .plain, preview: .init(title: title))
    }
}

private struct MailPeople: PeopleLookup {
    let people = ["Sam Okafor", "Samuel Okafor"].map {
        KnownPerson(id: UUID(), name: $0, nickname: nil, emails: ["sam@example.org"], username: nil, photo: nil)
    }

    func person(email: String) -> KnownPerson? { people.first { $0.emails.contains(email.lowercased()) } }
    func person(username: String) -> KnownPerson? { nil }
    func people(matching typed: String, limit: Int) -> [KnownPerson] {
        Array(people.filter { $0.name.lowercased().hasPrefix(typed.lowercased()) }.prefix(limit))
    }
}

/// Holds every fetch after the first until it's let go, like a slow connection. What it hands back
/// is what it held when Mail opened, so it knows nothing saved since.
private actor SlowStore: MailStore {
    let mailbox: Mailbox
    private var opens = 0
    private var held: CheckedContinuation<Void, Never>?

    init(_ mailbox: Mailbox) { self.mailbox = mailbox }

    var isHolding: Bool { held != nil }

    func letGo() {
        held?.resume()
        held = nil
    }

    func open(progress: @escaping @Sendable (MailDownload) -> Void) async throws -> MailOpening {
        opens += 1
        if opens > 1 { await withCheckedContinuation { held = $0 } }
        return MailOpening(mailbox: mailbox)
    }

    func save(_ marks: [UUID: MailMarks]) async throws {}
    func save(_ settings: MailSettings) async throws {}
    func erase(_ messages: Set<UUID>) async throws {}
    func data(of attachment: UUID) async throws -> Data { Data() }
    func save(_ draft: MailDraft) async throws {}
    func discard(draft: UUID) async throws {}
    func send(_ draft: MailDraft) async throws -> MailSendResult {
        MailSendResult(recipients: [], sent: nil, keptCopy: false, remaining: nil)
    }
}

/// Which accounts a store was made for, in order.
@MainActor private final class Made {
    var accounts: [String?] = []
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let dana = MailAddress(name: "Dana Whitfield", address: "dana@usetotality.com")
private let sam = MailAddress(name: "Sam Ortiz", address: "sam@ortizbuilds.example")

private func message(_ marks: MailMarks = MailMarks()) -> MailMessage {
    MailMessage(
        conversationID: UUID(), from: dana, to: [MailAddress(address: "mckay@usetotality.com")], subject: "Saturday",
        date: now, body: .plain("Are we still on?"), route: .betweenAccounts, marks: marks
    )
}

private actor CapturingTaskMaker: TaskMaker {
    let module = ModuleID.tasks
    let kinds: Set<ContentKind> = []
    private(set) var drafts: [TaskDraft] = []

    func makeTask(_ draft: TaskDraft) async throws -> TaskMade {
        drafts.append(draft)
        return TaskMade(id: UUID(), title: draft.title, place: "Inbox")
    }
}

@MainActor
@Suite struct MailModelTests {
    private func opened(_ messages: [MailMessage], settings: MailSettings = MailSettings()) async -> (MailModel, FakeStore) {
        let store = FakeStore(Mailbox(address: "mckay@usetotality.com", messages: messages, settings: settings))
        let model = MailModel(store: store, now: { now })
        await model.load()
        return (model, store)
    }

    @Test func aMissingKeyAndAFailureAreDifferentScreens() async {
        let noKey = MailModel(store: FakeStore(Mailbox(), failure: .noKey))
        await noKey.load()
        #expect(noKey.phase == .noKey)
        let failed = MailModel(store: FakeStore(Mailbox(), failure: .unavailable))
        await failed.load()
        #expect(failed.phase == .failed)
    }

    @Test func mailAlreadyShowingStaysWhenACheckFails() async {
        let message = MailMessage(
            conversationID: UUID(), from: sam, to: [MailAddress(address: "mckay@usetotality.com")], subject: "Deck plans",
            date: now, body: .plain("Attached."), route: .outside, marks: MailMarks()
        )
        let (model, store) = await opened([message])
        await store.set(failure: .unavailable)
        await model.refresh()
        #expect(model.phase == .ready)
        #expect(model.checkFailed)
        #expect(model.mailbox.messages.count == 1)
        #expect(!model.isChecking)
        // Syncs are quiet, so one failed check isn't mentioned. Three in a row are.
        #expect(!model.problemHasLasted)
        await model.refresh()
        await model.refresh()
        #expect(model.problemHasLasted)
        await store.set(failure: nil)
        await model.refresh()
        #expect(!model.checkFailed)
        #expect(!model.problemHasLasted)
    }

    @Test func askingAboutOneMessageNeverUsesTheLatestReplyInItsThread() async {
        let first = message()
        let reply = MailMessage(
            conversationID: first.conversationID, from: sam, to: [dana], subject: first.subject,
            date: now.addingTimeInterval(60), body: .plain("Sunday instead."), route: .betweenAccounts, marks: MailMarks()
        )
        let (model, _) = await opened([first, reply])
        model.query = "a different subject"
        let reference = MailMessageReference(id: first.id)
        #expect(model.messageForAsk(reference)?.body == first.body)
        #expect(MailMessageReference(itemID: first.conversationID.uuidString) == nil)
        #expect(model.messageForAsk(MailMessageReference(id: UUID())) == nil)
        model.request(reference)
        #expect(model.requestedConversation == first.conversationID)
        #expect(model.requestedMessage == reference)
        #expect(model.place == .folder(first.marks.folder))
        #expect(model.mailbox.conversation(first.conversationID, in: model.place)?.messages.contains { $0.id == first.id } == true)
        model.requestFromSearch(first.conversationID)
        #expect(model.requestedMessage == nil)
    }

    @Test func bothMailTaskActionsKeepTheSubjectAndSenderMailboxOrigins() async throws {
        var received = message()
        let gmail = UUID()
        received.outsideAccount = OutsideAccountLabel(id: gmail, provider: .gmail, address: "reader@gmail.example")
        let sent = MailMessage(
            conversationID: received.conversationID, from: MailAddress(address: "mckay@usetotality.com"),
            to: [received.from], subject: "Re: Saturday", date: now.addingTimeInterval(60),
            body: .plain("I can make it."), route: .betweenAccounts, marks: MailMarks(folder: .sent)
        )
        let (model, _) = await opened([received, sent])
        let conversation = try #require(model.mailbox.conversation(received.conversationID, in: .inbox))
        let maker = CapturingTaskMaker()
        model.taskMaker = maker
        await model.addToTasks(conversation, waiting: false)
        await model.addToTasks(conversation, waiting: true)
        let drafts = await maker.drafts
        #expect(drafts.map(\.source.itemID) == Array(repeating: received.conversationID.uuidString, count: 2))
        #expect(drafts.allSatisfy { $0.source.mailOrigins == [.outsideMailbox(gmail), .totality] })
        #expect(drafts.first?.title == sent.subject)
        #expect(drafts.last?.title.contains(received.from.displayName) == true)
        #expect(drafts.last?.source.waiting != nil)
    }

    // MARK: The home page

    @Test func theSmallTileSaysWhatsUnreadAndWhoWroteLast() async {
        let older = MailMessage(
            conversationID: UUID(), from: sam, to: [MailAddress(address: "mckay@usetotality.com")], subject: "Deck plans",
            date: now.addingTimeInterval(-3_600), body: .plain("Attached."), route: .outside, marks: MailMarks(isUnread: true)
        )
        let (model, _) = await opened([message(MailMarks(isUnread: true)), older])
        let newest = model.homeConversations(5)
        #expect(model.glance.lines == ["2 unread", "Dana Whitfield", sam.displayName])
        #expect(!model.glance.isQuiet)
        #expect(model.glance.lineTargets == [
            nil,
            NotificationTarget(module: .mail, kind: "conversation", item: newest[0].id.uuidString),
            NotificationTarget(module: .mail, kind: "conversation", item: newest[1].id.uuidString),
        ])
        #expect(newest.map(\.subject) == ["Saturday", "Deck plans"])
        #expect(model.glanceConversation(at: 1) == newest.first?.id)
        #expect(model.glanceConversation(at: 2) == newest.last?.id)
        #expect(model.glanceConversation(at: 3) == nil)
        #expect(model.glanceConversation(at: 0) == nil)
    }

    @Test func aQuietInboxSaysSoWithoutRaisingItsVoice() async {
        let (model, _) = await opened([message(MailMarks(isUnread: false))])
        #expect(model.glance.lines == ["No unread mail", "Dana Whitfield"])
        #expect(model.glance.isQuiet)
        #expect(model.glance.lineTargets.count == 2)
        #expect(model.glance.lineTargets[1]?.module == .mail)
        let (empty, _) = await opened([])
        #expect(empty.glance == ModuleGlance(lines: ["No unread mail"], isQuiet: true))
        #expect(empty.glanceConversation(at: 1) == nil)
    }

    @Test func beforeMailOpensTheTileOnlyInvitesYouIn() async {
        let model = MailModel(store: FakeStore(Mailbox(), failure: .noKey))
        #expect(model.glance == ModuleGlance(lines: ["Open inbox"], isQuiet: true), "Never claims a check that isn't running")
        await model.load()
        #expect(model.glance == ModuleGlance(lines: ["Open inbox"], isQuiet: true), "A key problem is shown in Mail, not on the home page")
        #expect(model.glanceConversation(at: 1) == nil)
    }

    @Test func storedHomeInboxStillGetsItsFirstLiveCheck() async {
        let store = FakeStore(Mailbox(address: "mckay@usetotality.com", messages: [message(MailMarks(isUnread: true))]))
        let model = MailModel(store: store, now: { now })
        await model.showStored()
        #expect(model.phase == .ready)
        #expect(!model.checkedMailbox)
        #expect(model.glance.lines.first == "1 unread")
        await model.warmForHome()
        #expect(model.checkedMailbox)
        #expect(model.glance.lines.first == "1 unread")
    }

    @Test func theTileSettlesWhenNothingStartedTheCheck() async {
        let store = FakeStore(Mailbox(address: "mckay@usetotality.com", messages: [message(MailMarks(isUnread: true))]))
        let model = MailModel(store: store, now: { now })
        #expect(model.glance.lines != ["Checking your mail"], "Not loading, so it doesn't say so")
        await model.warmForHome()
        #expect(model.phase == .ready)
        #expect(model.glance.lines.first == "1 unread")
        await model.warmForHome()
        #expect(model.phase == .ready, "Calling it again is harmless")
    }

    @Test func aFailedCheckEndsInAnErrorStateNotASpinner() async {
        let model = MailModel(store: FakeStore(Mailbox(), failure: .unavailable))
        await model.warmForHome()
        #expect(model.phase == .failed)
        #expect(model.glance == ModuleGlance(lines: ["Open inbox"], isQuiet: true))
    }

    @Test func theBadgeCountsOnlyUnreadMailNewSinceMailWasSeen() {
        let defaults = UserDefaults(suiteName: "MailBadgeTests-\(UUID().uuidString)")!
        let badge = MailBadge(defaults: defaults)
        let old = message(MailMarks(isUnread: true))
        func later(_ marks: MailMarks) -> MailMessage {
            MailMessage(
                conversationID: UUID(), from: dana, to: [MailAddress(address: "mckay@usetotality.com")], subject: "Later",
                date: now.addingTimeInterval(120), body: .plain("Hi"), route: .betweenAccounts, marks: marks
            )
        }
        let fresh = later(MailMarks(isUnread: true))
        let mailbox = Mailbox(address: "mckay@usetotality.com", messages: [old, fresh])
        // First run: nothing before now counts, so a 27-message backlog never sits on the icon.
        #expect(badge.count(in: mailbox, now: now.addingTimeInterval(300)) == 0)
        badge.markSeen(now: now.addingTimeInterval(-60))
        #expect(badge.count(in: mailbox, now: now) == 2)
        badge.markSeen(now: now.addingTimeInterval(60))
        #expect(badge.count(in: mailbox, now: now) == 1, "Only what arrived after Mail was last seen")
        let read = later(MailMarks(isUnread: false))
        #expect(badge.count(in: Mailbox(address: "mckay@usetotality.com", messages: [old, read]), now: now) == 0, "Reading clears it")
        badge.markSeen(now: now.addingTimeInterval(300))
        #expect(badge.count(in: mailbox, now: now) == 0, "Opening Mail clears it")
    }

    @Test func onlyTheInboxReachesTheHomePage() async {
        let spam = MailMessage(
            conversationID: UUID(), from: sam, to: [MailAddress(address: "mckay@usetotality.com")], subject: "You won a prize",
            date: now.addingTimeInterval(60), body: .plain("Click here."), route: .outside, marks: MailMarks(folder: .spam, isUnread: true)
        )
        let (model, _) = await opened([message(MailMarks(isUnread: false)), spam])
        #expect(model.homeConversations(5).map { $0.subject } == ["Saturday"])
        #expect(model.homeUnread == 0)
    }

    @Test func aConversationTappedOnTheHomePageOpensInTheInbox() async {
        let (model, _) = await opened([message()])
        model.place = .folder(.sent)
        model.query = "plans"
        let id = model.homeConversations(1)[0].id
        model.requestFromHome(id)
        #expect(model.place == .inbox)
        #expect(model.query.isEmpty)
        #expect(model.requestedConversation == id)
    }

    @Test func anActionShowsAtOnceAndReachesTheStore() async {
        let (model, store) = await opened([message()])
        await model.perform(.archive, on: model.conversations)
        #expect(model.conversations.isEmpty)
        #expect(model.undo?.label == "Archived")
        #expect(await store.saved.count == 1)
    }

    @Test func undoPutsEverythingBackAndTellsTheStore() async {
        let (model, store) = await opened([message(MailMarks(isUnread: true))])
        await model.perform(.trash, on: model.conversations)
        await model.undoLast()
        #expect(model.conversations.count == 1)
        #expect(model.conversations[0].isUnread)
        #expect(model.mailbox.messages[0].marks.trashedAt == nil)
        #expect(model.undo == nil)
        #expect(await store.saved.count == 2)
    }

    @Test func undoSpeaksForTheLastActionOnly() async {
        let (model, _) = await opened([message(), message()])
        let first = model.conversations[0]
        let second = model.conversations[1]
        await model.perform(.archive, on: [first])
        await model.perform(.trash, on: [second])
        await model.undoLast()
        #expect(model.conversations.map(\.id) == [second.id])
    }

    @Test func undoTheBarWentAwayForDoesNothing() async {
        let (model, _) = await opened([message()])
        await model.perform(.archive, on: model.conversations)
        let shown = model.undo?.id
        await model.perform(.markUnread, on: model.mailbox.conversations(in: .folder(.archive)))
        model.dismissUndo(shown!)
        #expect(model.undo != nil)
    }

    @Test func openingAConversationReadsItWithoutOfferingUndo() async {
        let (model, _) = await opened([message(MailMarks(isUnread: true))])
        await model.markRead(model.conversations[0])
        #expect(!model.conversations[0].isUnread)
        #expect(model.undo == nil)
    }

    @Test func severalAtOnceCountAsOneAction() async {
        let (model, store) = await opened([message(), message(), message()])
        model.beginSelecting()
        model.toggle(model.conversations[0])
        model.toggle(model.conversations[1])
        await model.perform(.archive, on: model.selected)
        #expect(model.conversations.count == 1)
        #expect(model.undo?.label == "Archived: 2 conversations")
        #expect(!model.isSelecting)
        #expect(await store.saved.count == 1)
    }

    @Test func changingPlaceEndsSelecting() async {
        let (model, _) = await opened([message()])
        model.beginSelecting(model.conversations[0])
        model.place = .starred
        #expect(!model.isSelecting)
        #expect(model.selection.isEmpty)
    }

    @Test func deletingForeverOffersNoUndoAndErases() async {
        let (model, store) = await opened([message(MailMarks(folder: .trash, trashedAt: now))])
        model.place = .folder(.trash)
        let ids = Set(model.mailbox.messages.map(\.id))
        await model.deleteForever(model.conversations)
        #expect(model.mailbox.messages.isEmpty)
        #expect(model.undo == nil)
        #expect(await store.erased == [ids])
    }

    @Test func oldTrashGoesOnOpen() async {
        let old = message(MailMarks(folder: .trash, trashedAt: now.addingTimeInterval(-Mailbox.trashLifetime - 60)))
        let (model, store) = await opened([old, message()])
        #expect(model.mailbox.messages.count == 1)
        #expect(await store.erased == [[old.id]])
    }

    @Test func blockingCanBeUndone() async {
        let (model, store) = await opened([message()])
        await model.block(dana)
        #expect(model.conversations.isEmpty)
        #expect(model.mailbox.settings.blockedSenders == [dana.key])
        await model.undoLast()
        #expect(model.conversations.count == 1)
        #expect(model.mailbox.settings.blockedSenders.isEmpty)
        #expect(await store.savedSettings.last?.blockedSenders.isEmpty == true)
    }

    /// A block made in Social or Messages reaches their Totality address, and only that one.
    @Test func blockingAPersonCoversTheirTotalityAddress() async {
        let (model, store) = await opened([message()])
        await model.setPersonBlocked("Eli_Park", true)
        #expect(model.mailbox.settings.blockedSenders == ["eli_park@usetotality.com"])
        #expect(model.conversations.count == 1, "nobody else's mail moves")
        #expect(await store.savedSettings.last?.blockedSenders == ["eli_park@usetotality.com"])
        await model.setPersonBlocked("eli_park", false)
        #expect(model.mailbox.settings.blockedSenders.isEmpty)
    }

    @Test func undoTakesBackTheActionAndNothingSince() async {
        let (model, _) = await opened([message(MailMarks(isUnread: true))])
        let conversation = model.conversations[0]
        await model.perform(.archive, on: [conversation])
        await model.markRead(model.mailbox.conversations(in: .folder(.archive))[0])
        await model.addFolder(named: "Taxes")
        await model.undoLast()
        #expect(model.conversations.map(\.id) == [conversation.id])
        #expect(!model.conversations[0].isUnread)
        #expect(model.mailbox.settings.folders.map(\.name) == ["Taxes"])
    }

    @Test func undoingABlockKeepsEveryOtherSetting() async {
        let (model, store) = await opened([message()])
        await model.block(dana)
        await model.addFolder(named: "Taxes")
        await model.alwaysLoadImages(from: sam)
        await model.undoLast()
        #expect(model.conversations.count == 1)
        #expect(model.mailbox.settings.blockedSenders.isEmpty)
        #expect(model.mailbox.settings.folders.map(\.name) == ["Taxes"])
        #expect(model.mailbox.settings.alwaysLoadImages == [sam.key])
        #expect(await store.savedSettings.last == model.mailbox.settings)
    }

    @Test func undoingABlockOfSomeoneAlreadyBlockedLeavesThemBlocked() async {
        let (model, _) = await opened([message()], settings: MailSettings(blockedSenders: [dana.key]))
        await model.block(dana)
        await model.undoLast()
        #expect(model.mailbox.settings.blockedSenders == [dana.key])
    }

    @Test func whatChangesDuringAFetchOutlivesIt() async {
        let store = SlowStore(Mailbox(address: "mckay@usetotality.com", messages: [message(), message(), message()]))
        let model = MailModel(store: store, now: { now })
        await model.load()
        let archived = model.conversations[0]
        let deleted = model.conversations[1]
        let kept = model.conversations[2]
        let fetch = Task { await model.load() }
        while !(await store.isHolding) { await Task.yield() }
        await model.perform(.archive, on: [archived])
        await model.deleteForever([deleted])
        await model.addFolder(named: "Taxes")
        await store.letGo()
        await fetch.value
        #expect(model.conversations.map(\.id) == [kept.id])
        #expect(model.mailbox.conversations(in: .folder(.archive)).map(\.id) == [archived.id])
        #expect(model.mailbox.messages.count == 2)
        #expect(model.mailbox.settings.folders.map(\.name) == ["Taxes"])
    }

    @Test func aFetchAfterwardsTakesWhatTheStoreSays() async {
        let store = SlowStore(Mailbox(address: "mckay@usetotality.com", messages: [message()]))
        let model = MailModel(store: store, now: { now })
        await model.load()
        await model.perform(.archive, on: model.conversations)
        let fetch = Task { await model.load() }
        while !(await store.isHolding) { await Task.yield() }
        await store.letGo()
        await fetch.value
        #expect(model.conversations.count == 1)
    }

    @Test func anotherAccountGetsANewModelOnItsOwnStore() async {
        let made = Made()
        let mail = MailAccountModel { account in
            made.accounts.append(account)
            let messages = account == "dana" ? [message()] : []
            return FakeStore(Mailbox(address: "\(account ?? "nobody")@usetotality.com", messages: messages))
        }
        mail.use(account: "dana")
        let first = mail.current
        await first.load()
        first.query = "Saturday"
        #expect(first.conversations.count == 1)
        mail.use(account: "sam")
        let second = mail.current
        #expect(second !== first)
        #expect(second.phase == .loading(nil))
        #expect(second.mailbox.messages.isEmpty)
        #expect(second.query.isEmpty)
        await second.load()
        #expect(second.mailbox.address == "sam@usetotality.com")
        #expect(second.conversations.isEmpty)
        mail.use(account: "sam")
        #expect(mail.current === second)
        #expect(made.accounts == [nil, "dana", "sam"])
    }

    @Test func aKeyChangeStartsOverAndDropsTheReader() async {
        let made = Made()
        let mail = MailAccountModel { account in
            made.accounts.append(account)
            return FakeStore(Mailbox(address: "mckay@usetotality.com", messages: [message()]))
        }
        mail.use(account: "mckay")
        mail.receiver = FakeReader()
        let before = mail.current
        #expect(before.canSaveToReader)
        mail.keyChanged()
        #expect(mail.current !== before)
        #expect(!mail.current.canSaveToReader)
        #expect(made.accounts == [nil, "mckay", "mckay"])
        mail.receiver = FakeReader()
        #expect(mail.current.canSaveToReader)
    }

    @Test func offlineChangesWaitSayHowManyAndGoThroughLater() async {
        let (model, store) = await opened([message(), message()])
        await store.set(offline: true)
        await model.perform(.archive, on: [model.conversations[0]])
        await model.perform(.star, on: [model.conversations[0]])
        #expect(model.isOffline)
        #expect(model.waiting == 2)
        #expect(model.conversations.count == 1)
        #expect(model.notice == nil)
        #expect(await store.saved.isEmpty)

        await model.load()
        #expect(model.isOffline)
        #expect(model.waiting == 2)
        #expect(model.conversations.count == 1)

        await store.set(offline: false)
        await model.load()
        #expect(!model.isOffline)
        #expect(model.waiting == 0)
        #expect(await store.saved.count == 1)
        #expect(await store.saved[0].count == 2)
    }

    @Test func offlineDeleteWaitsToo() async {
        let (model, store) = await opened([message(MailMarks(folder: .trash, trashedAt: now))])
        model.place = .folder(.trash)
        await store.set(offline: true)
        await model.deleteForever(model.conversations)
        await model.load()
        #expect(model.mailbox.messages.isEmpty)
        #expect(model.waiting == 1)
    }

    @Test func aFolderGoesToArchiveNotAway() async {
        let folder = MailOwnFolder(name: "Travel")
        let (model, _) = await opened([message(MailMarks(folder: .own(folder.id)))], settings: MailSettings(folders: [folder]))
        model.place = .folder(.own(folder.id))
        await model.remove(folder)
        #expect(model.place == .inbox)
        #expect(model.mailbox.settings.folders.isEmpty)
        #expect(model.mailbox.messages[0].marks.folder == .archive)
    }

    @Test func folderNamesAreCheckedAgainstEveryOtherName() async {
        let (model, _) = await opened([])
        await model.addFolder(named: "  Travel ")
        await model.addFolder(named: "travel")
        await model.addFolder(named: "INBOX")
        await model.addFolder(named: "   ")
        #expect(model.mailbox.settings.folders.map(\.name) == ["Travel"])
        #expect(model.notice != nil)
    }

    @Test func aFolderCanChangeItsOwnCapitals() async {
        let (model, _) = await opened([])
        await model.addFolder(named: "travel")
        await model.rename(model.mailbox.settings.folders[0], to: "Trips")
        #expect(model.mailbox.settings.folders[0].name == "Trips")
    }

    @Test func savingToTheReaderNeedsAReceiver() async {
        let (model, _) = await opened([])
        let attachment = MailAttachment(name: "lease.pdf", mimeType: "application/pdf", size: 10)
        #expect(!model.canSaveToReader)
        #expect(await model.saveToReader(attachment) == nil)
        #expect(model.notice == "Unlock the Reader to save this attachment.")
        let reader = FakeReader()
        model.receiver = reader
        await model.saveToReader(attachment)
        #expect(await reader.files == ["lease.pdf"])
        #expect(model.notice == "Saved lease.pdf to the Reader.")
    }

    @Test func aCachedPartialMailboxCannotConfirmAConversationIsGone() async {
        let id = UUID().uuidString
        let partial = MailModel(store: FakeStore(Mailbox()))
        await partial.showStored()
        #expect(partial.phase == .ready && partial.hasConversation(id) == nil)

        let full = MailModel(store: FakeStore(Mailbox(isFull: true)))
        await full.load()
        #expect(full.hasConversation(id) == false)
    }

    @Test func attachmentReceiptSurvivesSourceLossAndChecksTheReaderCopy() async throws {
        let (model, store) = await opened([])
        let attachment = MailAttachment(name: "lease.pdf", mimeType: "application/pdf", size: 10)
        let reader = FakeReader()
        model.receiver = reader
        async let one = model.saveToReader(attachment)
        async let two = model.saveToReader(attachment)
        let receipts = await [one, two]
        let receipt = try #require(receipts.compactMap { $0 }.first)
        #expect(await reader.files.count == 1)

        await store.set(failure: .unavailable)
        #expect(await model.saveToReader(attachment) == receipt)
        var opened: ContentRef?
        model.onOpenInReader = { opened = $0 }
        await model.openInReader(receipt)
        #expect(opened == receipt)
        await reader.trash(receipt)
        opened = nil
        await model.openInReader(receipt)
        #expect(opened == nil)
        #expect(await model.saveToReader(attachment) == nil)
        #expect(model.notice?.contains("didn't open") == true)
        #expect(await reader.files.count == 1)
    }

    @Test func replacementMailboxKeepsTheLookupAndReaderCallbacksForTheCurrentModel() async throws {
        let account = MailAccountModel { _ in FakeStore(Mailbox()) }
        account.use(account: "mckay")
        account.people = MailPeople()
        account.receiver = FakeReader()
        var opened: ContentRef?
        account.onOpenInReader = { opened = $0 }
        let before = account.current
        let attachment = MailAttachment(name: "lease.pdf", mimeType: "application/pdf", size: 10)
        let oldReceipt = try #require(await before.saveToReader(attachment))
        account.use(account: "mckay", restart: true)
        await before.openInReader(oldReceipt)
        #expect(opened == nil && before.people == nil)

        let current = account.current
        let composer = MailComposer.new(in: current)
        composer.typed[.to] = "sam"
        #expect(composer.suggestions(for: .to).map(\.address) == ["sam@example.org"])
        let receipt = try #require(await current.saveToReader(attachment))
        await current.openInReader(receipt)
        #expect(opened == receipt)

        account.keyChanged()
        let locked = MailComposer.new(in: account.current)
        locked.typed[.to] = "sam"
        #expect(locked.suggestions(for: .to).isEmpty)
        account.people = MailPeople()
        account.use(account: nil)
        #expect(account.current.people == nil && current.people == nil)
    }
}

@Suite struct SampleMailTests {
    @Test func everyStateOpensAsItSays() async throws {
        let store = SampleMailStore(now: now, pause: .zero)
        #expect(try await !store.open { _ in }.mailbox.messages.isEmpty)
        await store.use(.empty)
        #expect(try await store.open { _ in }.mailbox.messages.isEmpty)
        await store.use(.offline)
        #expect(try await store.open { _ in }.isOffline)
        await store.use(.full)
        #expect(try await store.open { _ in }.mailbox.isFull)
        await store.use(.noKey)
        await #expect(throws: MailStoreError.noKey) { try await store.open { _ in } }
        await store.use(.failed)
        await #expect(throws: MailStoreError.unavailable) { try await store.open { _ in } }
    }

    @Test func theFirstDownloadReportsItsProgress() async throws {
        let store = SampleMailStore(scene: .download, now: now, pause: .zero)
        let seen = Seen()
        _ = try await store.open { download in Task { await seen.add(download.fraction) } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await seen.fractions.max() ?? 0 > 0.9)
    }

    @Test func everyAttachmentHasRealBytes() async throws {
        let store = SampleMailStore(now: now, pause: .zero)
        let attachments = try await store.open { _ in }.mailbox.messages.flatMap(\.attachments)
        #expect(!attachments.isEmpty)
        for attachment in attachments {
            let data = try await store.data(of: attachment.id)
            #expect(Int64(data.count) == attachment.size)
            #expect(data.count > 100)
        }
    }

    @Test func noSampleSenderIsARealDomain() {
        for message in SampleMail(now: now).mailbox.messages where !message.isUnreadable {
            for address in [message.from] + message.to {
                #expect(address.domain == "usetotality.com" || address.domain.hasSuffix(".example"))
            }
        }
    }

    private actor Seen {
        var fractions: [Double] = []
        func add(_ fraction: Double) { fractions.append(fraction) }
    }
}

@MainActor
@Suite struct MailHomeSearchTests {
    @Test func findsMailOnThisDeviceAndOpensItWhereItIs() async throws {
        let model = MailModel(store: SampleMailStore(now: now, pause: .zero), now: { now })
        #expect(model.searchHits("trailhead").isEmpty)
        await model.load()
        let hits = model.searchHits("saturday TRAILHEAD")
        let hit = try #require(hits.first)
        #expect(hit.module == .mail)
        #expect(hit.title.contains("Saturday trailhead plan"))
        #expect(model.searchHits("trailhead nowhere-at-all").isEmpty)

        model.query = "something else"
        let id = try #require(UUID(uuidString: hit.itemID))
        model.requestFromSearch(id)
        #expect(model.requestedConversation == id)
        #expect(model.query.isEmpty)
        #expect(model.mailbox.conversation(id, in: model.place) != nil)
    }
}

@MainActor
@Suite struct MailLaunchTests {
    @Test func savedMailShowsWithoutTheNetwork() async {
        let store = FakeStore(Mailbox(address: "mckay@usetotality.com", messages: [message(MailMarks(isUnread: true))]))
        let model = MailModel(store: store, now: { now })
        await model.showStored()
        #expect(model.phase == .ready)
        #expect(model.glance.lines.first == "1 unread", "The tile has mail the moment launch ends")
    }
}
