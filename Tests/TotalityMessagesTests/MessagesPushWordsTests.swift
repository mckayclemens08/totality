import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@Suite struct MessagesPushWordsTests {
    private let room = "!abc:usetotality.com"
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func words(_ message: PushedMessage, isDirect: Bool = true, name: String? = "Carter") -> AppNotification {
        MessagesPushWords.note(message, sender: "@carter:usetotality.com", senderName: name, roomID: room,
                               roomName: "Boulder crew", isDirect: isDirect, ownUserID: "@sam:usetotality.com", date: date)
    }

    @Test func aDirectMessageMatchesTheAppsOwnAlert() {
        let note = words(.text("Summit at 6?"))
        #expect(note.title == "Carter" && note.body == "Summit at 6?" && note.isPrivate)
        #expect(note.id == "messages.\(room).\(Int(date.timeIntervalSince1970 * 1000))")
        #expect(note.kind == MessagesNotifications.message && note.target.item == room && note.actions == [.reply, .markRead])
    }

    @Test func aMentionSaysSoAndShowsPlainWords() {
        let doc = Mention.item(module: .reader, kind: .doc, id: UUID(), title: "Launch plan").token
        let note = words(.text("@sam can you read " + doc + "?"), isDirect: false)
        #expect(note.kind == MessagesNotifications.mention)
        #expect(note.title == "Carter mentioned you in Boulder crew")
        #expect(note.body == "@sam can you read Launch plan?")
        #expect(words(.text("@someone_else hi")).kind == MessagesNotifications.message)
        #expect(words(.text("hi @sam"), isDirect: true).title == "Carter mentioned you")
        let plain = MessagesPushWords.note(.text("hi @sam"), sender: "@carter:usetotality.com", senderName: "Carter", roomID: room,
                                           roomName: "", isDirect: true, ownUserID: "@sam:usetotality.com", date: date, asMention: false)
        #expect(plain.kind == MessagesNotifications.message && plain.title == "Carter")
    }

    @Test func aCallSaysWhoAndOpensTheChat() {
        let ringing = words(.call)
        #expect(ringing.title == "Carter" && ringing.body == "Voice call" && ringing.subtitle == "")
        let id = UUID()
        let missed = MessagesPushWords.missedCall(from: "Carter", room: room, call: id, date: date)
        #expect(missed.title == "Carter" && missed.body == "Missed voice call")
        #expect(missed.id == "messages.call.\(id.uuidString.lowercased())")
        #expect(missed.target.item == room && missed.kind == MessagesNotifications.message)
        // Reading the chat clears its message alerts and leaves this one.
        let info = missed.target.userInfo
        #expect(MessagesNotifications.chat(ofPush: info) == nil)
        #expect(MessagesNotifications.chat(ofAlert: "totality." + missed.id) == nil)
        #expect(MessagesNotifications.isCallAlert(info, room: room))
        #expect(!MessagesNotifications.isCallAlert(info, room: "!other:usetotality.com"))
        #expect(!MessagesNotifications.isCallAlert(words(.text("Hi")).target.userInfo, room: room))
    }

    @Test func aCallSignalIsReadOnlyFromItsOwnKindOfNote() throws {
        let signal = VoiceSignal(id: UUID(), kind: .invite, sdp: "v=0")
        let payload = String(decoding: try JSONEncoder().encode(signal), as: UTF8.self)
        #expect(VoiceSignal(type: VoiceSignal.messageType, payload: payload) == signal)
        #expect(VoiceSignal(type: OnceEvent.messageType, payload: payload) == nil)
        #expect(VoiceSignal(type: VoiceSignal.messageType, payload: "{}") == nil)
        let long = VoiceSignal(id: UUID(), kind: .invite, sdp: String(repeating: "a", count: 24_000))
        #expect(VoiceSignal(type: VoiceSignal.messageType, payload: String(decoding: try JSONEncoder().encode(long), as: UTF8.self)) == nil)
    }

    @Test func callsSitBetweenTheMessagesAroundThem() {
        func message(_ id: String, _ offset: TimeInterval) -> ChatMessage {
            ChatMessage(id: id, sender: "@carter:usetotality.com", body: "Hi", isOwn: false, time: date.addingTimeInterval(offset))
        }
        func call(_ offset: TimeInterval) -> ChatCallRow {
            ChatCallRow(id: UUID(), title: "Missed voice call", detail: "", symbol: "phone", at: date.addingTimeInterval(offset))
        }
        let first = message("1", 0), second = message("2", 100)
        let old = call(-50), between = call(50), latest = call(200), later = call(300)
        let all = [later, latest, between, old]
        let sameTime = call(0)
        #expect(ChatTranscript.calls(all + [sameTime], after: nil, before: first) == [old])
        #expect(ChatTranscript.calls(all + [sameTime], after: first, before: second) == [sameTime, between])
        #expect(ChatTranscript.calls(all, after: first, before: second) == [between])
        #expect(ChatTranscript.calls(all, after: second, before: nil) == [latest, later])
        #expect(ChatTranscript.calls(all, after: nil, before: nil) == [old, between, latest, later])
    }

    @Test func openOnceCaptionsNeverCountAsMentions() {
        #expect(words(.image(filename: "totality-once-10s.jpg", caption: "@sam")).kind == MessagesNotifications.message)
    }

    /// Totality's own rooms carry a marker for a name, which nobody should read (2026-12-23).
    @Test func invitationsToAGroupSaySo() {
        func note(_ message: PushedMessage, _ name: String) -> AppNotification {
            MessagesPushWords.note(message, sender: "@carter:usetotality.com", senderName: "Carter", roomID: room, roomName: name,
                                   isDirect: false, ownUserID: "@sam:usetotality.com", date: date)
        }
        #expect(note(.invite, SharedRoomMarker.group.name).title == "Carter invited you to a group")
        #expect(note(.invite, SharedRoomMarker.tasks.name).title == "Carter shared a list with you")
        #expect(note(.invite, "Boulder crew").title == "Message request from Carter")
        #expect(note(.text("hi"), SharedRoomMarker.groupChannel.name).title == "Carter in a group")
    }

    @Test func aGroupsMessageNamesTheGroupAndChannel() {
        let note = MessagesPushWords.note(.text("hi"), sender: "@carter:usetotality.com", senderName: "Carter", roomID: room,
                                          roomName: SharedRoomMarker.groupChannel.name, isDirect: false, ownUserID: "@sam:usetotality.com", date: date,
                                          channel: ShareChannel(room: room, group: "Boulder crew", name: "routes", members: 4))
        #expect(note.title == "Carter in Boulder crew" && note.subtitle == "routes")
    }

    /// One invitation rang a friend's phone four times (2026-12-25): the group, then each channel.
    @Test func joiningAGroupRingsOnce() throws {
        func plan(_ marker: RoomMarker) throws -> PlannedAlert {
            let note = MessagesPushWords.note(.invite, sender: "@carter:usetotality.com", senderName: "Carter", roomID: room, roomName: marker.name,
                                              isDirect: false, ownUserID: "@sam:usetotality.com", date: date)
            return try #require(PlannedAlert.plan(note, preferences: NotificationPreferences(), now: date))
        }
        let group = try plan(SharedRoomMarker.group), channel = try plan(SharedRoomMarker.groupChannel), doc = try plan(SharedRoomMarker.groupDoc)
        #expect(!group.isQuiet && channel.isQuiet && doc.isQuiet)
        #expect(group.subtitle.isEmpty && group.thread == channel.thread && channel.thread == doc.thread)
        // There's nothing to accept or decline on a channel: it comes with the group.
        #expect(channel.body.isEmpty && !group.body.isEmpty)
        #expect(try !plan(SharedRoomMarker.tasks).isQuiet)
    }

    @Test func aGroupNamesTheChat() {
        #expect(words(.text("hi"), isDirect: false).title == "Carter in Boulder crew")
        #expect(words(.text("hi"), name: nil).title == "carter")
    }

    @Test func openOnceMediaNeverShowsItsCaption() {
        #expect(words(.image(filename: "totality-once-10s.jpg", caption: "secret")).body == "New photo")
        #expect(words(.video(filename: "totality-once-5s.mp4", caption: nil)).body == "New video")
        #expect(words(.image(filename: "IMG_1.jpg", caption: "Sunset")).body == "Photo: Sunset")
        #expect(words(.image(filename: "IMG_1.jpg", caption: nil)).body == "Photo")
    }

    @Test func statusesAndOthers() throws {
        let saved = String(decoding: try JSONEncoder().encode(OnceEvent(targetID: "$x", kind: .screenshot, media: .photo)), as: UTF8.self)
        #expect(words(.onceStatus(saved)).body == "Took a screenshot of your photo")
        #expect(words(.onceStatus("garbage")).body == "New message")
        #expect(words(.reaction).body == "Reacted to your message")
        #expect(words(.poll("Pizza?")).body == "Poll: Pizza?")
        #expect(words(.unknown).body == "New message")
    }

    @Test func anInviteIsARequest() {
        let note = words(.invite)
        #expect(note.kind == MessagesNotifications.request && note.title == "Message request from Carter")
        #expect(!note.isPrivate)
    }
}

@Suite struct MessagesStoreMoveTests {
    private let account = "11111111-2222-3333-4444-555555555555"

    private func folders() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("move-\(UUID().uuidString)")
        let old = root.appendingPathComponent("old"), new = root.appendingPathComponent("new")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        return (old, new)
    }

    @Test func movesTheWholeStoreOnce() throws {
        let (old, new) = try folders()
        let store = old.appendingPathComponent("Messages/\(account)")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data("keys".utf8).write(to: store.appendingPathComponent("matrix-sdk-crypto.sqlite3"))
        try MessagesStorePaths.move(account: account, from: old, to: new, fileManager: .default)
        let moved = new.appendingPathComponent("Messages/\(account)/matrix-sdk-crypto.sqlite3")
        #expect(try Data(contentsOf: moved) == Data("keys".utf8))
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test func neverTouchesAStoreAlreadyThere() throws {
        let (old, new) = try folders()
        for (base, text) in [(old, "old"), (new, "new")] {
            let store = base.appendingPathComponent("Messages/\(account)")
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: store.appendingPathComponent("db"))
        }
        try MessagesStorePaths.move(account: account, from: old, to: new, fileManager: .default)
        #expect(try Data(contentsOf: new.appendingPathComponent("Messages/\(account)/db")) == Data("new".utf8))
        #expect(try Data(contentsOf: old.appendingPathComponent("Messages/\(account)/db")) == Data("old".utf8))
    }

    @Test func nothingToMoveIsFine() throws {
        let (old, new) = try folders()
        try MessagesStorePaths.move(account: account, from: old, to: new, fileManager: .default)
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }
}

final class KeysInMemory: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: Data] = [:]
    func load(_ name: String) throws -> Data? { lock.withLock { secrets[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { secrets[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { secrets.removeValue(forKey: name) } }
}

@Suite struct MessagesKeySafetyTests {
    private let account = "11111111-2222-3333-4444-555555555555"

    @Test func aReplacedStoreKeyIsKeptAside() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let paths = try MessagesStorePaths(account: account, support: root.appendingPathComponent("s"), caches: root.appendingPathComponent("c"))
        let keys = KeysInMemory()
        let secrets = MessagesSecrets(keys: keys, account: account)
        try keys.save(Data("old-key".utf8), as: secrets.storeKeyName)
        let fresh = try secrets.storeKey(for: paths)
        #expect(fresh != Data("old-key".utf8))
        #expect(try keys.load(secrets.storeKeyName + ".replaced") == Data("old-key".utf8))
    }

    @Test func aStoreThatsThereKeepsItsKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let paths = try MessagesStorePaths(account: account, support: root.appendingPathComponent("s"), caches: root.appendingPathComponent("c"))
        try Data("db".utf8).write(to: paths.data.appendingPathComponent("matrix-sdk-crypto.sqlite3"))
        let keys = KeysInMemory()
        let secrets = MessagesSecrets(keys: keys, account: account)
        try keys.save(Data("key".utf8), as: secrets.storeKeyName)
        #expect(try secrets.storeKey(for: paths) == Data("key".utf8))
    }

    @Test func pushedAlertsAreMatchedToTheirChat() {
        let target = NotificationTarget(module: .messages, kind: "chat", item: "!room:x", owner: "a")
        #expect(MessagesNotifications.chat(ofPush: target.userInfo) == "!room:x")
        #expect(MessagesNotifications.chat(ofPush: ["room_id": "!plain:x"]) == "!plain:x")
        #expect(MessagesNotifications.chat(ofPush: [:]) == nil)
    }
}
