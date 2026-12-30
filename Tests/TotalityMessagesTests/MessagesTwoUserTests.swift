import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

/// Messages two-user device case (docs/two-user-test-plan.md §§1–2; server requests in `backend-tests/message-requests.test.js`).
/// §2 cases:
/// 1-2. Cross-key & forged room-scope swap: `ComposerStore` under another key fails `AES.GCM` authentication on A's draft, and reading a draft from another room (`!other`) under the same key also fails AAD authentication (`MessagesOnceTwoUserTests` in `OnceTests.swift:482` covers Once media; real Matrix SDK cross-key room isolation waits for Layer C).
/// 3. Same-phone switch: `MessagesSecrets` + `MessagesStorePaths` separate keys/paths per account, `MessagesModel.disconnect()` clears `chats`, `requests`, and wipes `ComposerStore`, and `ChatModel.close()` runs teardown once (push-word UserDefaults cleanup waits for Layer C / app teardown check).
/// 4-5. Request gate & block: covered on server (`backend-tests/message-requests.test.js`, `two-user.test.js`).
@Suite struct MessagesAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let keys = KeysInMemory()
        let first = UUID().uuidString.lowercased()
        let second = UUID().uuidString.lowercased()
        let a = MessagesSecrets(keys: keys, account: first)
        let b = MessagesSecrets(keys: keys, account: second)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try MessagesStorePaths(account: first, support: dir, caches: dir)
        let other = try MessagesStorePaths(account: second, support: dir, caches: dir)
        #expect(paths.data != other.data)
        let original = try a.storeKey(for: paths)
        #expect(try keys.load(b.storeKeyName) == nil)
        #expect(try b.storeKey(for: other) != original)
        #expect(try keys.load(a.storeKeyName) == original)
        #expect(a.sessionName != b.sessionName)
        #expect(a.storeKeyName != b.storeKeyName)
    }

    @MainActor @Test func disconnectClearsChatAndRequestPreviews() async throws {
        let account = UUID().uuidString.lowercased()
        let service = FakeService(account: account, user: "mira", chats: [
            ChatSummary(id: "!camp", title: "Trip planning", lastMessage: "Meet at noon"),
            ChatSummary(id: "!invite", title: "Trail club", isRequest: true, from: "@lee:usetotality.com"),
        ])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let composer = ComposerStore(directory: dir, storeKey: Data(repeating: 7, count: 32))
        service.composerStore = composer
        let room = composer.scoped(room: "!camp", thread: nil)
        let draft = Data("Bring water".utf8)
        try room.write(draft, as: "draft")
        #expect(try room.read("draft") == draft)
        let other = ComposerStore(directory: dir, storeKey: Data(repeating: 8, count: 32))
        do {
            _ = try other.scoped(room: "!camp", thread: nil).read("draft")
            Issue.record("Expected authenticationFailure for foreign key")
        } catch CryptoKitError.authenticationFailure {}
        let wrongRoom = composer.scoped(room: "!other", thread: nil)
        let campHash = SHA256.hash(data: Data("!camp\0".utf8)).map { String(format: "%02x", $0) }.joined()
        let otherHash = SHA256.hash(data: Data("!other\0".utf8)).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(otherHash), withIntermediateDirectories: true)
        let rawDraft = try Data(contentsOf: dir.appendingPathComponent(campHash).appendingPathComponent("draft"))
        try rawDraft.write(to: dir.appendingPathComponent(otherHash).appendingPathComponent("draft"))
        do {
            _ = try wrongRoom.read("draft")
            Issue.record("Expected authenticationFailure for swapped room")
        } catch CryptoKitError.authenticationFailure {}
        let model = MessagesModel(account: { account }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty || model.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.chats.count == 1 && model.requests.count == 1)
        await model.disconnect()
        #expect(model.chats.isEmpty && model.requests.isEmpty)
        #expect(throws: MessagesError.notSignedIn) { try room.read("draft") }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(model.phase == .idle && service.stopped)
    }

    @MainActor @Test func closingChatRunsTeardownOnceBeforeAccountSwitch() throws {
        let channel = FakeChannel()
        let suite = "msg-2u-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let chat = ChatModel(channel: channel, ownUserID: "@alice:usetotality.com", defaults: defaults)
        var teardowns = 0
        chat.onClosing = { teardowns += 1 }
        chat.close()
        chat.close()
        #expect(teardowns == 1)
    }

    /// Two people on one phone can be in the same chat. One reading it hides nothing from the other.
    @MainActor @Test func whatOnePersonViewedStaysUnreadForTheOther() async throws {
        let suite = "msg-2u-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sent = Date(timeIntervalSince1970: 1_796_724_000)
        func chat(_ user: String) async throws -> ChatModel {
            let channel = FakeChannel()
            channel.startingSetting = DisappearingState(setting: .afterViewing, since: sent.addingTimeInterval(-60))
            channel.startingMessages = [ChatMessage(id: "$a", sender: "@ana:x", body: "The gate code is 4417", isOwn: false, time: sent)]
            let chat = ChatModel(channel: channel, ownUserID: user, defaults: defaults)
            await chat.start()
            for _ in 0..<50 where chat.messages.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            return chat
        }
        let first = try await chat("@mira:x")
        #expect(first.messages.count == 1)
        first.close()
        let second = try await chat("@sam:x")
        #expect(second.messages.count == 1)
        second.close()
        let again = try await chat("@mira:x")
        #expect(again.messages.isEmpty)
        again.close()

        // A mark from before accounts were apart goes to whoever opens the chat first, and no one after.
        defaults.set(sent, forKey: "messages.viewedUpTo.!old")
        #expect(ViewedMark.read(room: "!old", user: "@mira:x", defaults) == sent)
        #expect(ViewedMark.read(room: "!old", user: "@sam:x", defaults) == nil)
        #expect(ViewedMark.read(room: "!old", user: "@mira:x", defaults) == sent)
    }

    @MainActor @Test func receiptAndTimerChoicesAreEachPersonsOwn() async throws {
        let suite = "msg-2u-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func connect(_ user: String) async -> MessagesModel {
            let account = UUID().uuidString.lowercased()
            let service = FakeService(account: account, user: user, chats: [])
            let model = MessagesModel(account: { account }, connector: { _ in service }, defaults: defaults)
            await model.connect()
            return model
        }
        let mira = await connect("mira")
        mira.setShareReadAndTyping(false)
        mira.setNewChatsDisappear(.day)
        #expect(!mira.shareReadAndTyping && mira.newChatsDisappear == .day)
        let sam = await connect("sam")
        #expect(sam.shareReadAndTyping && sam.newChatsDisappear == .off)
        sam.setShareReadAndTyping(true)
        let back = await connect("mira")
        #expect(!back.shareReadAndTyping && back.newChatsDisappear == .day)
        #expect(!MessagesPreferences.shareReadAndTyping(defaults, user: back.userID))
    }
}

extension MessagesAccountSwitchTwoUserTests {
    @MainActor @Test func anotherAccountCannotResumeAnInterruptedFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = FakeChannel()
        let owner = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        channel.composerStore = owner
        channel.chunkAction = { bytes in
            if bytes.count < ResumableUploadPlan.defaultChunkSize { throw MessagesError.offline }
            return "mxc://usetotality.com/notes"
        }
        let model = ChatModel(channel: channel)
        model.delivery.sendsInParts = true
        defer { model.close() }
        let bytes = Data(repeating: 17, count: ResumableUploadPlan.defaultChunkSize + 1)
        let id = try #require(model.delivery.add(name: "Notes.pdf", data: bytes, kind: .file("application/pdf")))
        await model.sendAttachments([id], reply: nil)
        let checkpoint = id.uuidString + ChatFileManifest.suffix
        #expect(try owner.scoped(room: channel.id, thread: nil).read(checkpoint) != nil)
        let other = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        do {
            _ = try other.scoped(room: channel.id, thread: nil).read(checkpoint)
            Issue.record("Another account recovered the attachment key")
        } catch CryptoKitError.authenticationFailure {}
        model.delivery.discard(id)
        #expect(try owner.scoped(room: channel.id, thread: nil).read(checkpoint) == nil)
    }
}
