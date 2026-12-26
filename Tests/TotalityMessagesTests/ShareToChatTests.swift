import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages
import TotalityUI

private let account = "8b3c1f0e-2d4a-4c6b-9e8f-0a1b2c3d4e5f"
private let postID = UUID(uuidString: "6F1D2B3A-0C4E-4A5B-8D7F-1A2B3C4D5E6F")!

private let request = ShareRequest(
    ref: ContentRef(module: .social, kind: .post, id: postID, keyRef: .plain, preview: .init(title: "Finally got up to Delicate Arch")),
    author: "maya", authorName: "Maya Reyes", snippet: "Finally got up to Delicate Arch", link: nil, linkReason: nil
)

/// One fake chat per ID, so a send's messages can be read back per chat.
private final class SharingService: MessagesService, @unchecked Sendable {
    let account = "8b3c1f0e-2d4a-4c6b-9e8f-0a1b2c3d4e5f"
    let userID = "@mckay_clemens:usetotality.com"
    private let lock = NSLock()
    private var channels: [String: FakeChannel] = [:]
    private var membershipChanged: (@Sendable () -> Void)?
    let summaries: [ChatSummary]
    var followerChannels: Set<String> = []
    var offline: Set<String> = []
    var ignored: [String] = []
    /// What each room is as it's asked about, the last one kept.
    var places: [RoomPlace] = [.chat]
    func place(of room: String) async -> RoomPlace {
        lock.withLock { places.count > 1 ? places.removeFirst() : places[0] }
    }

    init(_ summaries: [ChatSummary]) { self.summaries = summaries }

    func channel(_ id: String) -> FakeChannel {
        lock.withLock {
            if let found = channels[id] { return found }
            let made = FakeChannel()
            if summaries.first(where: { $0.id == id })?.isChannel == true {
                made.channelAccess = ChannelAccess(level: followerChannels.contains(id) ? 0 : ChannelPower.owner)
            }
            made.failSending = offline.contains(id)
            channels[id] = made
            return made
        }
    }

    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws { onChange(summaries) }
    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void) { onChange(.online) }
    func observeSharedRoomMembership(_ onChange: @escaping @Sendable () -> Void) {
        lock.withLock { membershipChanged = onChange }
    }
    func revokeMembership() {
        let callback = lock.withLock { membershipChanged }
        callback?()
    }
    func accept(_ chat: String) async throws {}
    func decline(_ chat: String) async throws {}
    func block(_ chat: String) async throws {}
    func startChat(with username: String) async throws -> String { "!dm" }
    func openChat(_ chat: String) async throws -> any ChatChannel { channel(chat) }
    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String { "!group" }
    func groupPhoto(_ location: String) async throws -> Data { Data() }
    func block(person: String, leaving chat: String?) async throws {}
    func blocked() async throws -> [String] { ignored }
    func unblock(_ person: String) async throws {}
    func leave(_ chat: String) async throws {}
    func settleKeys(recoverySecret: String?) async -> MessageKeys { .backedUp }
    func stop() async {}
}

@MainActor
private func connected(_ service: SharingService) async -> MessagesModel {
    let model = MessagesModel(account: { account }, connector: { _ in service })
    await model.connect()
    return model
}

private func chats(_ count: Int) -> [ChatSummary] {
    (0..<count).map { ChatSummary(id: "!chat\($0)", title: "Person \($0)", lastActivity: Date(timeIntervalSince1970: Double(1_000 - $0))) }
}

@MainActor
@Test func reviewedShareSendsTheExactCopyOnlyAfterDeliveryIsConfirmed() async throws {
    let service = SharingService(chats(1))
    let model = await connected(service)
    let url = try #require(URL(string: "https://www.openstreetmap.org/relation/1084152"))
    let snapshot = ShareRequest(module: .hiking, kind: .hike, title: "Timpanogos via Aspen Grove", publicLink: url, disclosure: "Public trail link")
    let delivery = ShareDelivery(request: snapshot, owner: account)
    let channel = service.channel("!chat0")
    _ = await model.share(delivery, note: "", to: ["!chat0"], canDeliver: { false })
    #expect(channel.sent.isEmpty)
    service.ignored = ["@mckay_test:usetotality.com"]
    let rejected = await model.share(delivery, note: "", to: ["!chat0"])
    #expect(rejected.failed["!chat0"] != nil && channel.sent.isEmpty)
    service.ignored = []
    channel.extraPeople = ["@eve:usetotality.com"]
    let crowded = await model.share(delivery, note: "", to: ["!chat0"])
    #expect(crowded.failed["!chat0"] != nil && channel.sent.isEmpty)
    channel.extraPeople = []
    channel.knowsPeople = false
    let unsure = await model.share(delivery, note: "", to: ["!chat0"])
    #expect(unsure.failed["!chat0"] != nil && channel.sent.isEmpty)
    channel.knowsPeople = true
    let result = await model.share(delivery, note: "  Saturday morning? ", to: ["!chat0"])
    #expect(result.sent == ["!chat0"])
    #expect(channel.sent == ["Timpanogos via Aspen Grove\n\(url.absoluteString)", "Saturday morning?"])
}

@MainActor
@Test func contactCopyStagesOnceInTheChosenChatWithoutSending() async {
    let service = SharingService(chats(2))
    let model = await connected(service)
    await Task.yield()
    let text = "Rowan Vale\nMobile: +1 (801) 555-0148"
    #expect(!model.stageContactDraft(text, in: "!chat0", owner: "another-account"))
    #expect(model.stageContactDraft(text, in: "!chat0", owner: account))
    #expect(model.requestedChat == "!chat0")
    #expect(await model.takeContactDraft(in: "!chat1") == nil)
    #expect(await model.takeContactDraft(in: "!chat0") == text)
    #expect(await model.takeContactDraft(in: "!chat0") == nil)
    #expect(service.channel("!chat0").sent.isEmpty)
}

@MainActor
@Test func aRoomLinkIsWithheldWhenTheSendersSourceCanNoLongerBeRead() async throws {
    let service = SharingService(chats(1))
    let model = await connected(service)
    let link = try #require(SharedRoomLink(kind: .doc, room: "!moab:usetotality.com", item: UUID()))
    let roomRequest = ShareRequest(roomLink: link, title: "Moab trip plan")
    model.sharedContent = SharedContentHooks(
        resolve: { _, _ in .failed }, revision: { [] }, open: { _, _ in .failed }, openAuthor: { _ in },
        resolveRoom: { _ in .unavailable(author: nil) }
    )
    let denied = await model.share(roomRequest, note: "", to: ["!chat0"])
    #expect(!denied.allSent && service.channel("!chat0").sent.isEmpty)
}

@MainActor private final class SharedCardMembership {
    var joined = true
}

@MainActor
@Test(arguments: [SharedRoomLink.Kind.doc, .list])
func shownSharedCardClearsOnMembershipRevocation(_ kind: SharedRoomLink.Kind) async throws {
    let service = SharingService(chats(1))
    let model = await connected(service)
    let link = try #require(SharedRoomLink(kind: kind, room: "!moab:usetotality.com", item: UUID()))
    let live: SharedCardState = kind == .doc
        ? .live(.init(title: "Moab trip plan", excerpt: "Meet at Sand Flats.", status: "Can view"))
        : .live(.init(title: "Camp checklist", status: "2 of 4 items done"))
    let membership = SharedCardMembership()
    let hooks = SharedContentHooks(
        resolve: { _, _ in .failed }, revision: { [model.sharedContentRevision] },
        open: { _, _ in .failed }, openAuthor: { _ in },
        resolveRoom: { item in item == link && membership.joined ? live : .unavailable(author: nil) }
    )
    var presentation = SharedCardPresentation<[UUID]>()
    let before = hooks.revision()
    let granted = await hooks.resolveRoom(link)
    presentation.show(granted, for: before, current: hooks.revision())
    #expect(presentation.visible(for: before) == live)

    membership.joined = false
    service.revokeMembership()
    for _ in 0..<10 where hooks.revision() == before { await Task.yield() }
    let revoked = hooks.revision()
    #expect(revoked != before)
    #expect(presentation.visible(for: revoked) == nil)
    presentation.clear()
    presentation.show(granted, for: before, current: revoked)
    #expect(presentation.visible(for: revoked) == nil)
    let denied = await hooks.resolveRoom(link)
    presentation.show(denied, for: revoked, current: hooks.revision())
    #expect(presentation.visible(for: revoked) == .unavailable(author: nil))
}

@MainActor
@Test func aCardAsksAgainWhenAccessChangesWhileItLoads() async throws {
    var access = 1
    var asked: [Int] = []
    let answer = await SharedCardPresentation<Int>.settle(1, current: { access }) {
        asked.append(access)
        // Home sets Social up while the first answer is on its way.
        if asked.count == 1 { access = 2 }
        return .unavailable(author: "\(asked.count)")
    }
    #expect(asked == [1, 2])
    #expect(answer?.key == 2)
    #expect(answer?.state == .unavailable(author: "2"))
    // One that never stops changing says it couldn't load, instead of loading for good.
    let never = await SharedCardPresentation<Int>.settle(0, current: { access }) { access += 1; return .unavailable(author: nil) }
    #expect(never?.state == .failed)
}

@MainActor
@Test func aSharedPostGoesToEachPickedChatAsTheLinkWithTheNoteUnderIt() async {
    let service = SharingService(chats(3))
    let model = await connected(service)
    let result = await model.share(request, note: "  This is the spot.  ", to: ["!chat0", "!chat2"])
    #expect(result.allSent && result.sent == ["!chat0", "!chat2"])
    #expect(service.channel("!chat0").sent == [request.messageText, "This is the spot."])
    #expect(service.channel("!chat2").sent == [request.messageText, "This is the spot."])
    #expect(service.channel("!chat1").sent.isEmpty, "chats that weren't picked get nothing")
    #expect(!request.messageText.contains("Delicate"), "the message holds the post's id, never its words")
}

@MainActor
@Test func noNoteMeansOnlyTheLinkIsSent() async {
    let service = SharingService(chats(1))
    let model = await connected(service)
    _ = await model.share(request, note: "   ", to: ["!chat0"])
    #expect(service.channel("!chat0").sent == [request.messageText])
}

@MainActor
@Test func aSendReachesAtMostTenChats() async {
    let service = SharingService(chats(14))
    let model = await connected(service)
    let result = await model.share(request, note: "", to: (0..<14).map { "!chat\($0)" })
    #expect(result.sent.count == ShareLimits.maxTargets)
    #expect(service.channel("!chat12").sent.isEmpty && service.channel("!chat13").sent.isEmpty)
}

@MainActor
@Test func aChatThatFailsDoesNotStopTheOthers() async {
    let service = SharingService(chats(3))
    service.offline = ["!chat1"]
    let model = await connected(service)
    let result = await model.share(request, note: "", to: ["!chat0", "!chat1", "!chat2"])
    #expect(result.sent == ["!chat0", "!chat2"])
    #expect(result.failed.keys.sorted() == ["!chat1"] && !result.allSent)
}

@MainActor
@Test func onlyChannelsYouCanPostInAreTargets() async {
    let list = chats(1) + [
        ChatSummary(id: "!mine", title: "My updates", isChannel: true),
        ChatSummary(id: "!followed", title: "Trail news", isChannel: true),
    ]
    let service = SharingService(list)
    service.followerChannels = ["!followed"]
    let model = await connected(service)
    #expect(await model.postableChannels() == ["!mine"])
    let result = await model.share(request, note: "", to: ["!followed", "!mine"])
    #expect(result.sent == ["!mine"] && result.failed["!followed"] != nil)
    #expect(service.channel("!followed").sent.isEmpty, "a follower's post is never attempted")
}

@MainActor
@Test func retryQueuesOnlyTheFailedNoteAcrossMixedTargets() async {
    let service = SharingService(chats(2))
    let model = await connected(service)
    let target = service.channel("!chat0")
    let note = "This is where we parked."
    target.sharedSend = { text in if text == note { throw MessagesError.offline } }
    let delivery = ShareDelivery(request: request, owner: account)

    let first = await model.share(delivery, note: note, to: ["!chat0", "!chat1"])
    #expect(first.sent == ["!chat1"])
    #expect(first.failed["!chat0"]?.contains("note") == true)
    #expect(target.sent == [request.messageText])

    target.sharedSend = nil
    let second = await model.share(delivery, note: note, to: ["!chat0", "!chat1"])
    #expect(second.allSent)
    #expect(target.sent == [request.messageText, note])
    #expect(service.channel("!chat1").sent == [request.messageText, note])
}

@MainActor
@Test func anUnconfirmedNoteIsNeverQueuedAgainFromThatSheet() async {
    let service = SharingService(chats(1))
    let model = await connected(service)
    let channel = service.channel("!chat0")
    let note = "Meet at the north trailhead."
    channel.sharedSend = { text in if text == note { throw MessagesError.deliveryUnknown } }
    let delivery = ShareDelivery(request: request, owner: account)
    let first = await model.share(delivery, note: note, to: ["!chat0"])
    #expect(first.failed["!chat0"]?.contains("couldn’t be confirmed") == true)
    channel.sharedSend = nil
    let retry = await model.share(delivery, note: note, to: ["!chat0"])
    #expect(!retry.allSent)
    #expect(channel.sent == [request.messageText])
}

@MainActor
@Test func retryChecksChannelAccessAndASecondTapCannotResendTheItem() async {
    let service = SharingService([ChatSummary(id: "!channel", title: "Trail reports", isChannel: true)])
    let model = await connected(service)
    let channel = service.channel("!channel")
    let delivery = ShareDelivery(request: request, owner: account)
    let note = "Saturday’s route."
    channel.sharedSend = { text in
        if text == note { throw MessagesError.offline }
        _ = await model.share(delivery, note: note, to: ["!channel"])
    }
    _ = await model.share(delivery, note: note, to: ["!channel"])
    #expect(channel.sent == [request.messageText])

    channel.sharedSend = nil
    channel.channelAccess = ChannelAccess(level: 0)
    let retry = await model.share(delivery, note: note, to: ["!channel"])
    #expect(!retry.allSent)
    #expect(channel.sent == [request.messageText])
}

@MainActor
@Test func dismissingAShareOrChangingOwnerPreventsDelivery() async {
    let service = SharingService(chats(1))
    let model = await connected(service)
    let current = ShareDelivery(request: request, owner: account)
    let old = ShareDelivery(request: request, owner: "a different account")
    let dismissed = await model.share(current, note: "An optional note.", to: ["!chat0"], canDeliver: { false })
    let switched = await model.share(old, note: "", to: ["!chat0"])
    #expect(!dismissed.allSent && !switched.allSent)
    #expect(service.channel("!chat0").sent.isEmpty)
}

@MainActor
private final class ShareLifetime {
    var isOpen = true
}

@MainActor
@Test func closingTheSheetDuringTheItemSendPreventsTheNoteAndRemainingChats() async {
    let service = SharingService(chats(2))
    let model = await connected(service)
    let lifetime = ShareLifetime()
    service.channel("!chat0").sharedSend = { _ in
        await MainActor.run { lifetime.isOpen = false }
    }
    let delivery = ShareDelivery(request: request, owner: account)
    let result = await model.share(delivery, note: "An optional note.", to: ["!chat0", "!chat1"]) { lifetime.isOpen }
    #expect(!result.allSent)
    #expect(service.channel("!chat0").sent == [request.messageText])
    #expect(service.channel("!chat1").sent.isEmpty)
}

@MainActor
@Test func askCanReadTheExactLocalChatEventAndIgnoresExpiredMedia() async {
    let now = Date()
    let expired = ChatMessage(id: "$past", sender: "@maya:usetotality.com", body: "Expired", isOwn: false,
                              time: now.addingTimeInterval(-7_200))
    let photo = ChatMessage(id: "$photo", sender: expired.sender, body: "Photo", isOwn: false, time: now,
                            kind: .photo(width: nil, height: nil), viewOnce: true)
    let gone = ChatMessage(id: "$gone", sender: expired.sender, body: "Opened photo", isOwn: false, time: now,
                           onceGone: true)
    let selected = ChatMessage(id: "$selected", sender: expired.sender, body: "Use the north trailhead.", isOwn: false, time: now)
    let reply = ChatMessage(id: "$reply", sender: expired.sender, body: "See you Saturday.", isOwn: false, time: now)
    let channel = FakeChannel()
    channel.startingMessages = [expired, photo, gone, selected, reply]
    channel.startingSetting = DisappearingState(setting: .hour, since: expired.time)
    let chat = ChatModel(channel: channel, ownUserID: nil)
    await chat.start(markingRead: false)
    for _ in 0..<20 {
        if chat.messages.contains(where: { $0.id == selected.id }), chat.disappearing == .hour { break }
        await Task.yield()
    }
    defer { chat.close() }

    #expect(chat.messageForAsk(chat.askID(for: selected))?.copyableText == selected.body)
    #expect(chat.messageForAsk(chat.askID(for: expired)) == nil)
    #expect(chat.messageForAsk(chat.askID(for: photo)) == nil)
    #expect(chat.messageForAsk(chat.askID(for: gone)) == nil)
    #expect(chat.messageForAsk("!different:homeserver:$selected") == nil)
}

@Test func theChatAskMenuExcludesViewOnceAndGoneMessages() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("Sources/TotalityMessages/Views/ChatView.swift"), encoding: .utf8)
    let action = try #require(source.components(separatedBy: "onAskTotality:").dropFirst().first)
    let condition = action.prefix(while: { $0 != "{" }).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    #expect(condition.contains("|| message.viewOnce || message.onceGone"))
    #expect(condition.hasSuffix("? nil :"))
}

@Test func theChatListReadsSharedAPostNotItsLink() {
    let shared = ChatSummary(id: "!a", title: "Ana", lastMessage: request.messageText)
    #expect(shared.lastLine == "Shared a post")
    #expect(ChatSummary(id: "!b", title: "Dad", lastMessage: "See you at 6").lastLine == "See you at 6")
    // The chat list marks your own last message, a shared item included.
    let sent = ChatSummary(id: "!d", title: "Mum", lastMessage: "You: " + (shared.lastMessage ?? ""))
    #expect(sent.lastLine == "You: Shared a post")
    #expect(ChatSummary(id: "!c", title: "New").lastLine == nil)
}

@Test func aSharedLinkIsNotCopiedAsText() {
    let link = ChatMessage(id: "$1", sender: "@a:x", body: request.messageText, isOwn: true, time: Date())
    #expect(link.copyableText == nil)
    #expect(ChatMessage(id: "$2", sender: "@a:x", body: "hello", isOwn: true, time: Date()).copyableText == "hello")
}

/// Leaving a chat and starting over leaves two with the same person. The send sheet offers the one they're in.
@Test func someoneWithTwoChatsIsOfferedOnce() {
    let ana = "@ana_ruiz:usetotality.com"
    let list = [
        ChatSummary(id: "!left", title: "ana_ruiz", otherPerson: ana, isEmptied: true),
        ChatSummary(id: "!group", title: "Lake trip", isGroup: true),
        ChatSummary(id: "!now", title: "ana_ruiz", otherPerson: ana),
        ChatSummary(id: "!older", title: "ana_ruiz", otherPerson: ana),
        ChatSummary(id: "!sam", title: "sam", otherPerson: "@sam:usetotality.com", isEmptied: true),
    ]
    let offered = list.oncePerPerson { !$0.isEmptied && !$0.isCrowded }
    #expect(offered.map(\.id) == ["!group", "!now", "!sam"])
    // Home goes by the newest, or the switch would show that Ana left.
    #expect(list.oncePerPerson().map(\.id) == ["!left", "!group", "!sam"])
}

/// A chat someone else was added to never stands in for the private one.
@Test func aChatWithSomeoneElseInItIsNotOfferedAsThePerson() {
    let ana = "@ana_ruiz:usetotality.com"
    let list = [
        ChatSummary(id: "!three", title: "ana_ruiz", otherPerson: ana, isCrowded: true),
        ChatSummary(id: "!two", title: "ana_ruiz", otherPerson: ana),
    ]
    #expect(list.oncePerPerson { !$0.isEmptied && !$0.isCrowded }.map(\.id) == ["!two"])
}

/// An alert can open a chat before Messages has connected, or before the chat has arrived (2026-12-23).
@MainActor
@Test func aChatOpensFromAnAlertBeforeMessagesHasConnected() async throws {
    let service = SharingService(chats(1))
    service.places = [.missing, .missing, .chat]
    let model = MessagesModel(account: { account }, connector: { _ in service })
    let chat = try await model.open("!chat0")
    #expect(model.phase == .ready && service.places == [.chat], "it waited for the chat to arrive")
    chat.close()
}

@MainActor
@Test func anInvitationToAGroupIsNeverOpenedAsAChat() async throws {
    let service = SharingService(chats(1))
    let model = await connected(service)
    service.places = [.groupInvite]
    await #expect(throws: MessagesError.notAChat(.groupInvite)) { _ = try await model.open("!group") }
    // A channel opened from its group is a chat; one an alert names goes through its group.
    service.places = [.groupChannel]
    await #expect(throws: MessagesError.notAChat(.groupChannel)) { _ = try await model.open("!general") }
    model.managedChats["!general"] = "#general"
    try await model.open("!general").close()
}

/// Friends tapped a group's invitation and saw Messages open and close again (2026-12-25).
@MainActor
@Test func anAlertAboutAnotherModulesRoomNeverStopsInMessages() async throws {
    let service = SharingService(chats(1))
    let unconnected = MessagesModel(account: { account }, connector: { _ in service })
    service.places = [.groupInvite]
    #expect(await unconnected.placeElsewhere(of: "!group") == .groupInvite, "it connects first instead of guessing")
    service.places = [.missing, .missing, .groupInvite]
    #expect(await unconnected.placeElsewhere(of: "!late") == .groupInvite, "a room that's still arriving is waited for")
    let model = await connected(service)
    #expect(await model.placeElsewhere(of: "!group") == .groupInvite)
    service.places = [.module(.tasks)]
    #expect(await model.placeElsewhere(of: "!list") == .module(.tasks))
    model.arrival = .milliseconds(200)
    for place in [RoomPlace.chat, .request, .missing] {
        service.places = [place]
        #expect(await model.placeElsewhere(of: "!stranger") == nil)
    }
    // Asked in and not joined yet, a channel opened from its own group still opens.
    service.places = [.groupInvite]
    model.managedChats["!general"] = "#general"
    #expect(await model.placeElsewhere(of: "!general") == nil)
    try await model.open("!general").close()
}

@MainActor
@Test func signedOutSaysSoWithoutWaiting() async {
    let model = MessagesModel(account: { nil }, connector: { _ in throw MessagesError.offline })
    await #expect(throws: MessagesError.failed(MessagesError.notSignedIn.message)) { _ = try await model.open("!chat0") }
}

private actor Library: ReaderAttachmentSource, ContentReceiver {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.file]
    private(set) var kept: [ContentRef] = []
    let bytes = Data("%PDF-1.7 Atlas".utf8)
    func mailAttachments() -> [ReaderAttachment] { [] }
    func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) throws -> Data {
        guard item.fits(in: maxBytes) else { throw ReaderAttachmentError.tooLarge }
        return bytes
    }
    func copy(_ item: ReaderAttachment) throws -> URL { throw ReaderAttachmentError.missing }
    func attachable() -> [ContentRef] { kept }
    func current(_ ref: ContentRef) -> ContentRef? { kept.first { $0.id == ref.id } }
    func receive(noteTitled title: String, body: String) throws -> ContentRef { throw ReaderAttachmentError.missing }
    func receive(file data: Data, named filename: String) -> ContentRef {
        let id = UUID()
        kept.append(ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: filename)))
        return kept[kept.count - 1]
    }
}

@MainActor
@Test func aBookGoesToEachChatAsTheFileItself() async throws {
    let service = SharingService(chats(2))
    let model = await connected(service)
    let library = Library()
    let id = UUID()
    let file = ReaderAttachment(
        ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: "Atlas")),
        filename: "Atlas.pdf", mimeType: "application/pdf", detail: "PDF", byteCount: 14
    )
    // Without the Reader open there's nothing to send, and nothing goes.
    let closed = await model.share(ShareRequest(file: file), note: "", to: ["!chat0"])
    #expect(closed.failed["!chat0"] != nil && service.channel("!chat0").uploaded.isEmpty)
    model.readerAttachments = library
    let result = await model.share(ShareRequest(file: file), note: "Page 12", to: ["!chat0", "!chat1"])
    #expect(result.allSent)
    for chat in ["!chat0", "!chat1"] {
        #expect(service.channel(chat).uploaded == ["Atlas.pdf"])
        #expect(service.channel(chat).sent == ["Page 12"], "the title isn't sent as well")
    }
    let big = ReaderAttachment(ref: file.ref, filename: "Atlas.pdf", mimeType: "application/pdf", detail: "PDF", byteCount: ReaderAttachment.largest + 1)
    let refused = await model.share(ShareRequest(file: big), note: "", to: ["!chat0"])
    #expect(refused.failed["!chat0"]?.contains("64 MB") == true)
}

@Test func onlyFilesTheReaderOpensOfferIt() {
    #expect(ReadableFile.opens("Atlas.PDF") && ReadableFile.opens("Dune.epub") && ReadableFile.opens("Plan.docx"))
    #expect(!ReadableFile.opens("song.flac") && !ReadableFile.opens("Atlas"))
}
