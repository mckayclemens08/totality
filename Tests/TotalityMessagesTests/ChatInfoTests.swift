import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

// MARK: Username suggestions

@Test func theTokenBeingTypedIsTheLastOne() {
    #expect(UsernameTyping.currentToken("ann") == "ann")
    #expect(UsernameTyping.currentToken("ann, bo") == "bo")
    #expect(UsernameTyping.currentToken("ann, @Bo") == "bo")
    #expect(UsernameTyping.currentToken("ann, ") == "")
    #expect(UsernameTyping.currentToken("") == "")
}

@Test func namesAlreadyTypedInFullAreNotSuggestedAgain() {
    #expect(UsernameTyping.finished("ann, bo") == ["ann"])
    #expect(UsernameTyping.finished("ann, bob, ") == ["ann", "bob"])
    #expect(UsernameTyping.finished("ann") == [])
}

@Test func aTappedSuggestionReplacesOnlyTheLastToken() {
    #expect(UsernameTyping.replacingCurrent(in: "ann, bo", with: "bobby", multiple: true) == "ann, bobby, ")
    #expect(UsernameTyping.replacingCurrent(in: "bo", with: "bobby", multiple: true) == "bobby, ")
    #expect(UsernameTyping.replacingCurrent(in: "bo", with: "bobby", multiple: false) == "bobby")
}

@Test func suggestionsShowPrefixMatchesFirstWithoutPickedPeople() {
    let found = [
        ProfileSuggestion(handle: "abbot", displayName: "Bo Abbot"),
        ProfileSuggestion(handle: "bob", displayName: nil),
        ProfileSuggestion(handle: "bobby", displayName: "Bobby"),
    ]
    let shown = UsernameTyping.shown(found, typing: "bo", excluding: ["bob"])
    #expect(shown.map(\.handle) == ["bobby", "abbot"])
    #expect(UsernameTyping.shown(found, typing: "", excluding: []).isEmpty)
    #expect(UsernameTyping.shown(found, typing: "b", excluding: [], limit: 2).count == 2)
}

// MARK: Followers and invited

@Test func invitedPeopleAreNotFollowersButStillCountTowardTheCap() {
    // Owner plus 12 who joined plus 3 pending: Matrix holds 16.
    #expect(ChannelCounts.followers(members: 16, invited: 3) == 12)
    #expect(ChannelLimits.room(members: 16) == ChannelLimits.maxMembers - 16)
    #expect(ChannelCounts.followers(members: 1, invited: 0) == 0)
    #expect(ChannelCounts.followers(members: 3, invited: 5) == 0)
}

@Test func aChannelInviteIsNamedFromItsTopicAlone() {
    #expect(ChannelMarker.isChannel(topic: ChannelMarker.topic))
    #expect(!ChannelMarker.isChannel(topic: nil))
    #expect(!ChannelMarker.isChannel(topic: "Weekend plans"))
    #expect(ChannelMarker.requestTitle(from: "mckay", isChannel: true) == "Channel from mckay")
    #expect(ChannelMarker.requestTitle(from: "mckay", isChannel: false) == "Group from mckay")
}

// MARK: Only followers may be invited to a channel

@Test func aChannelInviteNeedsEveryoneToFollowYou() {
    #expect(ChannelInviteRule.refusal(inviting: ["ana", "bea"], followers: ["ana", "bea", "cal"]) == nil)
    #expect(ChannelInviteRule.refusal(inviting: [], followers: []) == nil)
    let one = ChannelInviteRule.refusal(inviting: ["ana", "bea"], followers: ["ana"])
    #expect(one == "@bea doesn't follow you. You can only invite people who follow you.")
    let two = ChannelInviteRule.refusal(inviting: ["ana", "bea"], followers: [])
    #expect(two?.contains("don't follow you") == true)
    // When Social can't be asked, nothing goes through on a guess.
    #expect(ChannelInviteRule.refusal(inviting: ["ana"], followers: nil)?.contains("couldn't be checked") == true)
}

// MARK: Permissions and roster

@Test func whatEachPersonIsOfferedInAGroupOrChannel() {
    let owner = ChatPermissions(isChannel: true, level: ChannelPower.owner)
    #expect(owner.canRename && owner.canAddPeople && owner.canManageAdmins)
    let admin = ChatPermissions(isChannel: true, level: ChannelPower.admin)
    #expect(!admin.canRename && admin.canAddPeople && !admin.canManageAdmins)
    let follower = ChatPermissions(isChannel: true, level: ChannelPower.follower)
    #expect(!follower.canRename && !follower.canAddPeople && !follower.canManageAdmins)
    let groupMember = ChatPermissions(isChannel: false, level: 0)
    #expect(!groupMember.canRename && groupMember.canAddPeople && groupMember.leaveWarning == nil)
    #expect(ChatPermissions(isChannel: false, level: ChannelPower.admin).canRename)
    #expect(owner.leaveWarning != nil)
}

@Test func theRosterListsOwnerThenAdminsThenPeopleThenInvited() {
    let members = [
        ChatMember(id: "@zed:usetotality.com", level: 0),
        ChatMember(id: "@amy:usetotality.com", level: 0, invited: true),
        ChatMember(id: "@bea:usetotality.com", level: ChannelPower.admin),
        ChatMember(id: "@own:usetotality.com", level: ChannelPower.owner),
        ChatMember(id: "@cal:usetotality.com", level: 0),
    ]
    let ordered = ChatRoster.ordered(members, name: MessagesUsername.display).map { MessagesUsername.display($0.id) }
    #expect(ordered == ["own", "bea", "cal", "zed", "amy"])
    #expect(ChatRoster.admins(members).map { MessagesUsername.display($0.id) } == ["bea", "own"])
    #expect(ChatRoster.level(of: "@bea:usetotality.com", in: members) == ChannelPower.admin)
    #expect(ChatRoster.level(of: "@nobody:usetotality.com", in: members) == ChannelPower.follower)
    #expect(members[1].role == "Invited")
}

@Test func aGroupHasRoomForTwentyIncludingInvited() throws {
    try GroupMembers.check(current: 18, adding: 2)
    #expect(throws: MessagesError.self) { try GroupMembers.check(current: 18, adding: 3) }
    #expect(throws: MessagesError.self) { try GroupMembers.check(current: 20, adding: 1) }
}

// MARK: Muting

@MainActor @Test func aMutedChatMakesNoAlert() {
    let suite = UserDefaults(suiteName: "chat-info-mute-\(UUID().uuidString)")!
    let store = MutedChats(account: "ana", defaults: suite)
    #expect(!store.all.contains("!a:usetotality.com"))
    store.set("!a:usetotality.com", muted: true)
    #expect(store.all.contains("!a:usetotality.com"))
    store.set("!a:usetotality.com", muted: false)
    #expect(store.all.isEmpty)

    let now = Date()
    let chat = ChatSummary(
        id: "!a:usetotality.com", title: "Hikers", lastMessage: "Trailhead at 7", lastActivity: now, unread: 1,
        isGroup: true, lastSender: "@bea:usetotality.com"
    )
    let since = now.addingTimeInterval(-60)
    #expect(MessagesNotifications.notes(chats: [chat], requests: [], since: since).count == 1)
    #expect(MessagesNotifications.notes(chats: [chat], requests: [], since: since, muted: [chat.id]).isEmpty)
    // Broadcast channels (isGroup + isChannel) also ring when a post arrives after cursor.
    let channel = ChatSummary(
        id: "!ch:usetotality.com", title: "Updates", lastMessage: "New hike", lastActivity: now, unread: 1,
        isGroup: true, lastSender: "@carter:usetotality.com", isChannel: true
    )
    let notes = MessagesNotifications.notes(chats: [channel], requests: [], since: since)
    #expect(notes.count == 1)
    #expect(notes[0].title == "carter in Updates")
}

private final class CursorTestService: MessagesService, @unchecked Sendable {
    let account = "a"
    let userID = "@a:usetotality.com"
    private let lock = NSLock()
    private var onChats: (@Sendable ([ChatSummary]) -> Void)?
    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws {
        lock.withLock { onChats = onChange }
        onChange([])
    }
    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void) { onChange(.online) }
    func push(_ chats: [ChatSummary]) { lock.withLock { onChats }?(chats) }
    func accept(_ chat: String) async throws {}
    func decline(_ chat: String) async throws {}
    func block(_ chat: String) async throws {}
    func startChat(with username: String) async throws -> String { "" }
    func openChat(_ chat: String) async throws -> any ChatChannel { fatalError() }
    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String { "" }
    func groupPhoto(_ location: String) async throws -> Data { Data() }
    func block(person: String, leaving chat: String?) async throws {}
    func blocked() async throws -> [String] { [] }
    func unblock(_ person: String) async throws {}
    func leave(_ chat: String) async throws {}
    func startChannel(name: String, admins: [String]) async throws -> String { "" }
    func invite(_ usernames: [String], toChannel chat: String) async throws {}
    func settleKeys(recoverySecret: String?) async -> MessageKeys { .backedUp }
    func stop() async {}
}

@MainActor @Test func primingCursorPreventsSwallowingFirstPushNotification() async {
    let suite = UserDefaults(suiteName: "chat-info-prime-\(UUID().uuidString)")!
    let t0 = Date(timeIntervalSince1970: 1_795_000_000)
    let t1 = t0.addingTimeInterval(30)
    final class ClockBox: @unchecked Sendable { var now = Date() }
    let box = ClockBox()
    box.now = t0
    let service = CursorTestService()
    let model = MessagesModel(account: { "a" }, connector: { _ in service })
    await model.connect()
    let source = MessagesNotifications(model: model, defaults: suite, clock: { box.now })
    source.primeCursorIfNeeded()
    box.now = t1
    service.push([ChatSummary(
        id: "!dm:usetotality.com", title: "Carter", lastMessage: "Hey!", lastActivity: t1, unread: 1,
        isGroup: false, lastSender: "@carter:usetotality.com"
    )])
    let alerts = await source.newNotifications()
    #expect(alerts.count == 1)
    #expect(alerts[0].title == "Carter")
}

@MainActor @Test func aMentionCountsUnderNewerMessagesAndStopsAtAGroupsMute() {
    let now = Date()
    let since = now.addingTimeInterval(-60)
    let chat = ChatSummary(
        id: "!a:usetotality.com", title: "Hikers", lastMessage: "See you there", lastActivity: now, unread: 3,
        isGroup: true, lastSender: "@bea:usetotality.com", mentions: 1
    )
    let earlier = MessagesNotifications.notes(chats: [chat], requests: [], since: since, ownHandle: "ana")
    #expect(earlier.map(\.kind) == [MessagesNotifications.mention])
    #expect(earlier.first?.title == "You were mentioned in Hikers" && earlier.first?.body == "3 new messages")
    // One already told about isn't told again.
    let told = MessagesNotifications.notes(chats: [chat], requests: [], since: since, ownHandle: "ana", mentionsBefore: [chat.id: 1])
    #expect(told.map(\.kind) == [MessagesNotifications.message])
    // It breaks through a chat muted by itself, never a whole group's mute.
    #expect(MessagesNotifications.notes(chats: [chat], requests: [], since: since, muted: [chat.id], ownHandle: "ana").count == 1)
    #expect(MessagesNotifications.notes(
        chats: [chat], requests: [], since: since, muted: [chat.id], mutedByGroup: [chat.id], ownHandle: "ana"
    ).isEmpty)
}

@MainActor @Test func aRequestWithNoTimeAlertsOnce() async {
    let suite = UserDefaults(suiteName: "chat-info-request-\(UUID().uuidString)")!
    let service = CursorTestService()
    let model = MessagesModel(account: { "a" }, connector: { _ in service })
    await model.connect()
    let start = Date()
    let source = MessagesNotifications(model: model, defaults: suite, clock: { start })
    source.primeCursorIfNeeded()
    let chat = ChatSummary(id: "!dm:usetotality.com", title: "Bea", lastMessage: "Hi", lastActivity: start.addingTimeInterval(1), unread: 1, lastSender: "@bea:usetotality.com")
    service.push([chat])
    _ = await source.newNotifications()
    let later = MessagesNotifications(model: model, defaults: suite, clock: { start.addingTimeInterval(60) })
    service.push([chat, ChatSummary(id: "!r:usetotality.com", title: "Cal", isRequest: true, from: "@cal:usetotality.com")])
    #expect(await later.newNotifications().map(\.title) == ["Message request from cal"])
}
