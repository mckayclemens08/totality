import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import SwiftUI
import Testing
import TotalityCore
import UniformTypeIdentifiers
@testable import TotalityMessages

private let onceJan1 = Date(timeIntervalSince1970: 1_794_300_000)

private func sampleJPEG(width: Int = 80, height: Int = 80) throws -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let image = context.makeImage() else {
        throw MessagesError.failed("No CGImage")
    }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw MessagesError.failed("No JPEG destination")
    }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// Generates a minimal valid MP4 of the requested duration (in seconds) for testing video prep limits.
private func makeSilentMP4(seconds: Double) async throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("mp4")
    try? FileManager.default.removeItem(at: url)

    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 160,
        AVVideoHeightKey: 160,
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160,
            kCVPixelBufferHeightKey as String: 160,
        ]
    )
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)

    let fps: Int32 = 2
    let totalFrames = Int(ceil(seconds * Double(fps)))
    for frame in 0...totalFrames {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 160, 160, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        if let buffer = pixelBuffer {
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    return url
}

/// Shared two-user encrypted room simulation without a live server.
private final class TwoUserRoom: @unchecked Sendable {
    struct Entry {
        let id: String
        let sender: String
        let time: Date
        let body: String
        let kind: ChatMessage.Kind
        let viewOnce: Bool
        let onceSeconds: Int
        let caption: String?
        let decrypted: Bool
        let photoBytes: Data?
        let videoBytes: Data?
    }

    private let lock = NSLock()
    var entries: [Entry] = []
    var onceEvents: [(sender: String, time: Date, event: OnceEvent)] = []
    private var subscribers: [String: @Sendable ([ChatMessage]) -> Void] = [:]
    var isChannel = false
    var isEncrypted = true
    private var nextID = 1

    func nextEventID() -> String {
        lock.withLock {
            let id = "$ev\(nextID)"
            nextID += 1
            return id
        }
    }

    func channel(for userID: String) -> UserRoomChannel {
        UserRoomChannel(userID: userID, room: self)
    }

    func subscribe(userID: String, callback: @escaping @Sendable ([ChatMessage]) -> Void) {
        let msgs = lock.withLock {
            subscribers[userID] = callback
            return snapshot(for: userID)
        }
        callback(msgs)
    }

    func broadcast() {
        let subs = lock.withLock { subscribers }
        for (userID, cb) in subs {
            cb(lock.withLock { snapshot(for: userID) })
        }
    }

    func appendMedia(
        sender: String,
        body: String,
        kind: ChatMessage.Kind,
        viewOnce: Bool,
        onceSeconds: Int,
        caption: String?,
        photoBytes: Data?,
        videoBytes: Data?,
        time: Date = Date()
    ) {
        lock.withLock {
            entries.append(Entry(
                id: "$ev\(nextID)", sender: sender, time: time, body: body, kind: kind,
                viewOnce: viewOnce, onceSeconds: onceSeconds, caption: caption,
                decrypted: true, photoBytes: photoBytes, videoBytes: videoBytes
            ))
            nextID += 1
        }
        broadcast()
    }

    func appendOnceEvent(sender: String, event: OnceEvent, time: Date = Date()) {
        lock.withLock {
            onceEvents.append((sender: sender, time: time, event: event))
        }
        broadcast()
    }

    func photoData(for id: String) -> Data? {
        lock.withLock { entries.first(where: { $0.id == id })?.photoBytes }
    }

    func videoData(for id: String) -> Data? {
        lock.withLock { entries.first(where: { $0.id == id })?.videoBytes }
    }

    private func snapshot(for userID: String) -> [ChatMessage] {
        var opened: [String: [String: Date]] = [:]
        var replayed: [String: [String: Date]] = [:]
        var saved: [String: String] = [:]
        var notices: [ChatMessage] = []

        for (index, item) in onceEvents.enumerated() {
            let ev = item.event
            switch ev.kind {
            case .opened:
                var map = opened[ev.targetID, default: [:]]
                if map[item.sender] == nil { map[item.sender] = item.time }
                opened[ev.targetID] = map
            case .replayed:
                var oMap = opened[ev.targetID, default: [:]]
                if oMap[item.sender] == nil { oMap[item.sender] = item.time }
                opened[ev.targetID] = oMap
                var rMap = replayed[ev.targetID, default: [:]]
                if rMap[item.sender] == nil { rMap[item.sender] = item.time }
                replayed[ev.targetID] = rMap
            case .saved:
                saved[ev.targetID] = item.sender
                notices.append(ChatMessage(
                    id: "$notice-\(index)", sender: item.sender, body: "Saved",
                    isOwn: item.sender == userID, time: item.time,
                    kind: .onceNotice(.saved(media: ev.media ?? .photo, targetSender: ev.mediaSender ?? "")),
                    canReply: false
                ))
            case .unsaved:
                saved.removeValue(forKey: ev.targetID)
            case .screenshot:
                notices.append(ChatMessage(
                    id: "$notice-\(index)", sender: item.sender, body: "Screenshot",
                    isOwn: item.sender == userID, time: item.time,
                    kind: .onceNotice(.screenshot), canReply: false
                ))
            }
        }

        let msgs = entries.map { entry in
            ChatMessage(
                id: entry.id, sender: entry.sender, body: entry.body,
                isOwn: entry.sender == userID, time: entry.time, state: .sent,
                decrypted: entry.decrypted, kind: entry.kind,
                viewOnce: entry.viewOnce,
                onceSeconds: entry.onceSeconds, caption: entry.caption,
                openedBy: opened[entry.id] ?? [:],
                replayedBy: replayed[entry.id] ?? [:],
                savedBy: saved[entry.id]
            )
        }
        return (msgs + notices).sorted { $0.time < $1.time }
    }
}

private final class UserRoomChannel: ChatChannel, @unchecked Sendable {
    let userID: String
    let room: TwoUserRoom
    var title = "chat"
    var isGroup = false
    var otherPerson: String? = "@peer:usetotality.com"
    var extraPeople: [String] = []
    var photo: String? = nil
    var channelAccess: ChannelAccess? { room.isChannel ? ChannelAccess(level: ChannelPower.owner) : nil }
    var id = "!shared"

    init(userID: String, room: TwoUserRoom) {
        self.userID = userID
        self.room = room
    }

    func observe(messages: @escaping @Sendable ([ChatMessage]) -> Void, typing: @escaping @Sendable ([String]) -> Void) async {
        room.subscribe(userID: userID, callback: messages)
    }

    func loadEarlier() async {}
    func send(_ text: String, replyingTo: String?) async throws {
        room.appendMedia(sender: userID, body: text, kind: .text, viewOnce: false, onceSeconds: 10, caption: nil, photoBytes: nil, videoBytes: nil)
    }
    func sendPhoto(_ photo: OutgoingPhoto, replyingTo: String?) async throws {
        guard room.isEncrypted else { throw MessagesError.notEncrypted }
        room.appendMedia(
            sender: userID, body: "Photo", kind: .photo(width: photo.width, height: photo.height),
            viewOnce: photo.viewOnce, onceSeconds: photo.onceSeconds, caption: photo.caption,
            photoBytes: photo.data, videoBytes: nil
        )
    }
    func sendVideo(_ video: OutgoingVideo, replyingTo: String?) async throws {
        guard room.isEncrypted else { throw MessagesError.notEncrypted }
        let bytes = try Data(contentsOf: video.file)
        room.appendMedia(
            sender: userID, body: "Video", kind: .video(seconds: video.seconds),
            viewOnce: video.viewOnce, onceSeconds: video.onceSeconds, caption: video.caption,
            photoBytes: nil, videoBytes: bytes
        )
    }
    func sendOnceEvent(_ event: OnceEvent) async throws {
        guard room.isEncrypted else { throw MessagesError.notEncrypted }
        room.appendOnceEvent(sender: userID, event: event)
    }
    func retry(_ message: String) async throws {}
    func toggleReaction(_ key: String, on message: String) async throws {}
    func delete(_ message: String) async throws {}
    func photo(_ message: String, thumbnail: Bool) async throws -> Data {
        guard let data = room.photoData(for: message) else { throw MessagesError.failed("Gone") }
        return data
    }
    func video(_ message: String) async throws -> Data {
        guard let data = room.videoData(for: message) else { throw MessagesError.failed("Gone") }
        return data
    }
    func rename(_ name: String?) async throws {}
    func setPhoto(_ photo: GroupPhoto?) async throws {}
    func observeDisappearing(_ onChange: @escaping @Sendable (DisappearingState) -> Void) async { onChange(.off) }
    func setDisappearing(_ setting: Disappearing) async throws {}
    func markRead(share: Bool) async {}
    func setTyping(_ typing: Bool) async {}
    func close() {}
}

private final class MultiChatService: MessagesService, @unchecked Sendable {
    let account = "acc"
    let userID: String
    let chats: [ChatSummary]
    let channels: [String: any ChatChannel]

    init(userID: String, chats: [ChatSummary], channels: [String: any ChatChannel]) {
        self.userID = userID
        self.chats = chats
        self.channels = channels
    }

    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws { onChange(chats) }
    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void) { onChange(.online) }
    func accept(_ chat: String) async throws {}
    func decline(_ chat: String) async throws {}
    func block(_ chat: String) async throws {}
    func startChat(with username: String) async throws -> String { "" }
    func openChat(_ chat: String) async throws -> any ChatChannel {
        guard let ch = channels[chat] else { throw MessagesError.failed("Missing chat") }
        return ch
    }
    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String { "" }
    func groupPhoto(_ location: String) async throws -> Data { Data() }
    func block(person: String, leaving chat: String?) async throws {}
    func blocked() async throws -> [String] { [] }
    func unblock(_ person: String) async throws {}
    func leave(_ chat: String) async throws {}
    func settleKeys(recoverySecret: String?) async -> MessageKeys { .backedUp }
    func stop() async {}
}

@MainActor
private func waitSync() async {
    for _ in 0..<8 { await Task.yield() }
}

// MARK: - Open-once unit tests

@Suite struct OnceTests {
    @Test func filenameEncodesMediaKindAndDurationInsideEncryptedMetadata() {
        #expect(ViewOnce.defaultDurationSeconds == 10)
        #expect(VideoPrep.longest == 60)
        #expect(VideoPrep.onceLongest == 15)

        let pName = ViewOnce.filename(for: .photo, seconds: 10)
        let vName = ViewOnce.filename(for: .video, seconds: 15)
        #expect(ViewOnce.parse(filename: pName)?.mediaKind == .photo)
        #expect(ViewOnce.parse(filename: pName)?.seconds == 10)
        #expect(ViewOnce.parse(filename: vName)?.mediaKind == .video)
        #expect(ViewOnce.parse(filename: vName)?.seconds == 15)
        #expect(ViewOnce.parse(filename: ViewOnce.filename)?.mediaKind == .photo)
        #expect(ViewOnce.parse(filename: "photo.jpg") == nil)
    }

    @Test func openOnceVideosAreCutAt15SecondsWhileRegularVideosKeep60sLimit() async throws {
        // Its own folder: other suites reset the shared video folder when Messages connects.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let longVideo = try await makeSilentMP4(seconds: 20)
        defer { try? FileManager.default.removeItem(at: longVideo) }

        let oncePrepared = try await VideoPrep.prepareOnce(longVideo, outputDirectory: folder)
        defer { VideoFiles.remove(oncePrepared.file) }
        #expect(oncePrepared.viewOnce)
        #expect(oncePrepared.seconds <= VideoPrep.onceLongest + 0.1)
        let onceAsset = AVURLAsset(url: oncePrepared.file)
        let exportedSeconds = try await onceAsset.load(.duration).seconds
        #expect(exportedSeconds <= VideoPrep.onceLongest + 0.35, "Expected open-once export cut at 15s, got \(exportedSeconds)s")

        // Regular chat videos keep their 60s limit and are not cut at 15s.
        let regularPrepared = try await VideoPrep.prepare(longVideo, outputDirectory: folder)
        defer { VideoFiles.remove(regularPrepared.file) }
        let regularSeconds = try await AVURLAsset(url: regularPrepared.file).load(.duration).seconds
        #expect(regularSeconds > 16)
    }

    @Test func unopenedMediaExpiresAfter30Days() {
        let msg = ChatMessage(
            id: "$1", sender: "@ana:x", body: "Photo", isOwn: false,
            time: onceJan1, kind: .photo(width: 10, height: 10), viewOnce: true
        )
        #expect(!OnceRule.isExpired(msg, now: onceJan1.addingTimeInterval(29 * 86_400)))
        #expect(OnceRule.isExpired(msg, now: onceJan1.addingTimeInterval(30 * 86_400)))
        #expect(OnceRule.receiverStatus(for: msg, ownUserID: "@me:x", now: onceJan1.addingTimeInterval(30 * 86_400)) == .expired)
        #expect(!OnceRule.canOpen(msg, ownUserID: "@me:x", now: onceJan1.addingTimeInterval(30 * 86_400)))

        // Opened or saved messages do not expire as unopened.
        var openedMsg = msg
        openedMsg.openedBy["@me:x"] = onceJan1.addingTimeInterval(60)
        openedMsg.opened = true
        #expect(!OnceRule.isExpired(openedMsg, now: onceJan1.addingTimeInterval(40 * 86_400)))
    }

    @Test func directChatRedactsAfterRecipientReplay() {
        var message = ownOpenOncePhoto()
        message.replayedBy = ["@ana:x": onceJan1]
        #expect(DisappearingRule.due([message], state: .off, now: onceJan1, ownUserID: "@ana:x").isEmpty)

        message.replayedBy["@bob:x"] = onceJan1
        #expect(DisappearingRule.due([message], state: .off, now: onceJan1, ownUserID: "@ana:x").map(\.id) == [message.id])
    }

    @Test func groupWaitsThirtyDaysEvenAfterReplayOrRemovalFromChat() {
        var message = ownOpenOncePhoto()
        message.replayedBy = ["@bob:x": onceJan1]
        message.onceRemovedFromChat = true
        let expiry = onceJan1.addingTimeInterval(ViewOnce.expiryInterval)
        #expect(DisappearingRule.due([message], state: .off, now: expiry.addingTimeInterval(-1), isGroup: true).isEmpty)
        #expect(DisappearingRule.due([message], state: .off, now: expiry, isGroup: true).map(\.id) == [message.id])
    }

    @Test func savedMediaIsNotDueAfterReplayOrExpiry() {
        var message = ownOpenOncePhoto()
        message.replayedBy = ["@bob:x": onceJan1]
        message.savedBy = "@bob:x"
        let expiry = onceJan1.addingTimeInterval(ViewOnce.expiryInterval)
        #expect(DisappearingRule.due([message], state: .off, now: expiry).isEmpty)
    }

    @Test func directChatRedactsMediaRemovedFromChat() {
        var message = ownOpenOncePhoto()
        message.onceRemovedFromChat = true
        #expect(DisappearingRule.due([message], state: .off, now: onceJan1).map(\.id) == [message.id])
    }

    @Test func redactedMediaIsNoLongerDue() {
        var message = ownOpenOncePhoto()
        message.onceRemovedFromChat = true
        message.onceGone = true
        let expiry = onceJan1.addingTimeInterval(ViewOnce.expiryInterval)
        #expect(DisappearingRule.due([message], state: .off, now: expiry).isEmpty)
    }

    @Test func receiverWhoOpenedRedactedMediaCannotReplayIt() {
        let message = ChatMessage(
            id: "$1", sender: "@ana:x", body: "Photo", isOwn: false,
            time: onceJan1, kind: .photo(width: nil, height: nil), viewOnce: true,
            openedBy: ["@bob:x": onceJan1], onceGone: true
        )
        #expect(OnceRule.receiverStatus(for: message, ownUserID: "@bob:x", now: onceJan1) == .gone)
        #expect(!OnceRule.canOpen(message, ownUserID: "@bob:x", now: onceJan1))
    }

    private func ownOpenOncePhoto() -> ChatMessage {
        ChatMessage(
            id: "$1", sender: "@ana:x", body: "Photo", isOwn: true,
            time: onceJan1, kind: .photo(width: nil, height: nil), viewOnce: true
        )
    }

    @MainActor
    @Test func broadcastChannelsRefuseOpenOnceInChatAndBatchSend() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let channelRoom = TwoUserRoom()
        channelRoom.isChannel = true
        let dmRoom = TwoUserRoom()

        let service = MultiChatService(
            userID: "@me:x",
            chats: [
                ChatSummary(id: "!channel", title: "Updates", isChannel: true),
                ChatSummary(id: "!dm", title: "Ana", otherPerson: "@peer:usetotality.com", isChannel: false),
            ],
            channels: [
                "!channel": channelRoom.channel(for: "@me:x"),
                "!dm": dmRoom.channel(for: "@me:x"),
            ]
        )
        let model = MessagesModel(account: { "acc" }, connector: { _ in service }, defaults: defaults)
        await model.connect()
        await waitSync()

        // Direct open-once send to channel refuses.
        #expect(await !model.sendPhoto(try sampleJPEG(), to: "!channel", viewOnce: true))
        #expect(model.notice != nil)

        // Batch send skips broadcast channel and only delivers to eligible DM/group.
        let sent = await model.sendOnceBatch(
            photo: try sampleJPEG(),
            to: ["!channel", "!dm"],
            viewOnce: true,
            seconds: 10
        )
        #expect(sent == ["!dm"])
        #expect(channelRoom.entries.isEmpty)
        #expect(dmRoom.entries.count == 1)

        // Someone else joined Ana's chat: a photo offered under Ana's name goes to nobody.
        let dm = try #require(service.channels["!dm"] as? UserRoomChannel)
        dm.extraPeople = ["@eve:x"]
        #expect(await model.sendOnceBatch(photo: try sampleJPEG(), to: ["!dm"]).isEmpty)
        #expect(dmRoom.entries.count == 1 && model.notice != nil)
        dm.extraPeople = []

        // Ana left and Bob took her place before the chat opened: still nobody, and a recording stays for a retry.
        dm.otherPerson = "@bob:x"
        #expect(await model.sendOnceBatch(photo: try sampleJPEG(), to: ["!dm"]).isEmpty)
        dm.otherPerson = "@peer:usetotality.com"
        #expect(await model.sendOnceBatch(photo: try sampleJPEG(), to: ["!dm"], pickedFor: ["!dm": "@ana:x"]).isEmpty)
        #expect(dmRoom.entries.count == 1)

        // In-chat model also refuses open-once on a broadcast channel.
        let ch = try await model.open("!channel")
        await ch.start()
        await ch.sendPhoto(try sampleJPEG(), viewOnce: true)
        #expect(channelRoom.entries.isEmpty)
        #expect(ch.notice != nil)
        ch.close()
    }
}

// MARK: - Two-user tests

@Suite struct MessagesOnceTwoUserTests {
    @MainActor
    @Test func twoUsersOpenReplaySaveUnsaveAndScreenshotInE2EERoom() async throws {
        let room = TwoUserRoom()
        let anaDefaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let bobDefaults = try #require(UserDefaults(suiteName: UUID().uuidString))

        let ana = ChatModel(channel: room.channel(for: "@ana:x"), ownUserID: "@ana:x", defaults: anaDefaults)
        let bob = ChatModel(channel: room.channel(for: "@bob:x"), ownUserID: "@bob:x", defaults: bobDefaults)
        await ana.start()
        await bob.start()
        await waitSync()

        // A sends an open-once photo (default 10s).
        await ana.sendPhoto(try sampleJPEG(), viewOnce: true, seconds: 10, caption: "Summit")
        await waitSync()

        let anaSnap = try #require(ana.messages.first)
        let bobSnap = try #require(bob.messages.first)
        #expect(anaSnap.viewOnce && anaSnap.onceSeconds == 10 && anaSnap.caption == "Summit")
        if case .delivered = ana.senderStatus(for: anaSnap) {} else {
            Issue.record("Expected delivered status for sender")
        }
        #expect(bob.receiverStatus(for: bobSnap) == .unopened)
        #expect(await bob.photo(bobSnap, thumbnail: true) == nil, "Unopened once photo never returns thumbnail")

        // B opens once.
        let firstOpen = await bob.openOnce(bobSnap)
        #expect(firstOpen != nil)
        bob.finishOnceViewing(bobSnap, videoURL: nil)
        await waitSync()

        #expect(bob.receiverStatus(for: try #require(bob.messages.first)) == .canReplay)
        if case .opened = ana.senderStatus(for: try #require(ana.messages.first)) {} else {
            Issue.record("Expected opened status on A's side")
        }

        // B replays once, takes a screenshot, and then sees it exhausted.
        await bob.markScreenshot(on: bobSnap)
        let replay = await bob.openOnce(try #require(bob.messages.first))
        #expect(replay != nil)
        bob.finishOnceViewing(bobSnap, videoURL: nil)
        await waitSync()

        let bobAfter = try #require(bob.messages.first)
        #expect(bob.receiverStatus(for: bobAfter) == .replayed)
        #expect(await bob.openOnce(bobAfter) == nil, "Third open is refused")
        if case .replayed = ana.senderStatus(for: try #require(ana.messages.first(where: { !$0.isOnceNotice }))) {} else {
            Issue.record("Expected replayed status on A's side")
        }
        #expect(ana.messages.contains { $0.kind == .onceNotice(.screenshot) })

        // Saving in chat promotes it and removes when either user unsaves.
        #expect(await bob.saveOnce(bobAfter))
        await waitSync()
        let savedByBob = try #require(ana.messages.first(where: { $0.viewOnce }))
        #expect(savedByBob.savedBy == "@bob:x")
        #expect(ana.messages.contains {
            if case .onceNotice(.saved(.photo, _)) = $0.kind { true } else { false }
        })
        #expect(await bob.photo(savedByBob, thumbnail: true) != nil)

        // A removes the saved photo later; neither side shows it saved.
        #expect(await ana.unsaveOnce(savedByBob))
        await waitSync()
        let bobFinal = try #require(bob.messages.first(where: { $0.viewOnce }))
        #expect(bobFinal.savedBy == nil)

        ana.close()
        bob.close()
    }

    @MainActor
    @Test func groupRecipientsEachGetTheirOwnOpenAndReplay() async throws {
        let room = TwoUserRoom()
        let ana = ChatModel(channel: room.channel(for: "@ana:x"), ownUserID: "@ana:x", defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        let bob = ChatModel(channel: room.channel(for: "@bob:x"), ownUserID: "@bob:x", defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        let carol = ChatModel(channel: room.channel(for: "@carol:x"), ownUserID: "@carol:x", defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
        await ana.start()
        await bob.start()
        await carol.start()
        await waitSync()

        await ana.sendPhoto(try sampleJPEG(), viewOnce: true, seconds: 10)
        await waitSync()

        let bobMsg = try #require(bob.messages.first)
        #expect(await bob.openOnce(bobMsg) != nil)
        await waitSync()
        #expect(await bob.openOnce(try #require(bob.messages.first)) != nil)
        await waitSync()
        #expect(bob.receiverStatus(for: try #require(bob.messages.first)) == .replayed)

        // Carol still has her full open + 1 replay.
        let carolMsg = try #require(carol.messages.first)
        #expect(carol.receiverStatus(for: carolMsg) == .unopened)
        #expect(await carol.openOnce(carolMsg) != nil)
        await waitSync()
        #expect(carol.receiverStatus(for: try #require(carol.messages.first)) == .canReplay)

        ana.close()
        bob.close()
        carol.close()
    }
}

@Suite struct OnceLenientNameTests {
    @Test func unknownOnceNamesStayOpenOnce() {
        #expect(ViewOnce.parse(filename: "totality-once-90s.jpg")?.mediaKind == .photo)
        #expect(ViewOnce.parse(filename: "totality-once-10s.heic")?.mediaKind == .photo)
        #expect(ViewOnce.parse(filename: "totality-once-5s.mov")?.mediaKind == .video)
        #expect(ViewOnce.parse(filename: "totality-once-90s.jpg")?.seconds == ViewOnce.defaultDurationSeconds)
        #expect(ViewOnce.parse(filename: "photo.jpg") == nil)
        #expect(ViewOnce.parse(filename: "IMG_4491.JPG") == nil)
    }
}

@Suite("Open once from a group channel")
struct OnceFromAChannelTests {
    @MainActor @Test func openOnceFromAGroupChannelNamesItAndSendsThere() async throws {
        let room = TwoUserRoom()
        let service = MultiChatService(userID: "@me:x", chats: [], channels: ["!trail": room.channel(for: "@me:x")])
        let model = MessagesModel(account: { "acc" }, connector: { _ in service })
        await model.connect()
        #expect(model.onceRecipient("!trail") == nil)
        model.managedChats["!trail"] = "Trail talk"
        let named = try #require(model.onceRecipient("!trail"))
        #expect(OnceComposeSheet.sendLabel([named]) == "Send to Trail talk")
        #expect(await model.sendOnceBatch(photo: try sampleJPEG(), to: ["!trail"]) == ["!trail"])
        #expect(room.entries.count == 1)
    }
}

@Suite struct ChatPreviewTests {
    @Test func onlyRegularEncryptedMediaGetsAPreview() async throws {
        let bytes = try sampleJPEG(width: 90, height: 160)
        let field = try #require(await ChatPreview.field(thumbnail: bytes, viewOnce: false))
        let preview = ChatPreview(field: field, width: 90, height: 160)
        #expect(preview.blur == BlurCode.make(data: bytes))
        #expect(BlurCode.image(preview.blur) != nil)
        #expect(await ChatPreview.field(thumbnail: bytes, viewOnce: true) == nil)
        #expect(await ChatPreview.field(thumbnail: Data(), viewOnce: false) == nil)
        #expect(ChatPreview(field: String(field.dropLast()), width: nil, height: nil).blur == nil)
        #expect(ChatPreview(field: "foreign", width: 0, height: 0).ratio == nil)
    }

    @Test func videoAndPhotoFramesAreIndependentOfLoading() async throws {
        let field = await ChatPreview.field(thumbnail: try sampleJPEG(), viewOnce: false)
        for kind in [ChatMessage.Kind.video(seconds: 4), .photo(width: 90, height: 160)] {
            var message = ChatMessage(id: "trail", sender: "Sam", body: "", isOwn: false, time: .now, kind: kind)
            let legacy = bubble(ratio: message.mediaRatio)
            #expect(legacy == (message.isVideo ? CGSize(width: 240, height: 180) : CGSize(width: 180, height: 320)))
            for value in [nil, field, "unknown"] {
                message.preview = ChatPreview(field: value, width: 90, height: 160)
                #expect(bubble(ratio: message.mediaRatio) == CGSize(width: 180, height: 320))
            }
        }
    }

    @MainActor @Test func theDecodedStillLeavesWithItsBytes() async throws {
        let memory = PhotoMemory(limit: 1)
        let bytes = try sampleJPEG()
        memory["a"] = bytes
        #expect(await memory.decode(bytes, key: "a") != nil)
        #expect(memory.pictures["a"] != nil)
        memory["b"] = bytes
        #expect(memory.pictures["a"] == nil)
        #expect(await memory.decode(bytes, key: "a") == nil)
        _ = await memory.decode(bytes, key: "b")
        memory.removeAll()
        #expect(memory.pictures.isEmpty)
    }

    @Test func lateNoticesWaitForTheTopAndOpeningTargetsWin() {
        let first = ChatTop(hasPins: false, pinFailed: false, earlier: nil, timerBy: nil)
        let later = ChatTop(hasPins: true, pinFailed: true, earlier: "previous", timerBy: "Sam")
        #expect(later.displayed(atTop: false, held: first) == first)
        #expect(later.displayed(atTop: true, held: first) == later)
        #expect(first.displayed(atTop: false, held: later).hasPins)
        #expect(ChatScroll.sizeAnchor(thread: false, atBottom: false) == .top)
        #expect(ChatScroll.sizeAnchor(thread: false, atBottom: true) == .bottom)
        #expect(ChatScroll.sizeAnchor(thread: true, atBottom: true) == .top)
        #expect(ChatScroll.canFollow(searching: false, appointment: false, unread: false))
        #expect(!ChatScroll.canFollow(searching: true, appointment: false, unread: false))
        #expect(!ChatScroll.canFollow(searching: false, appointment: true, unread: false))
        #expect(!ChatScroll.canFollow(searching: false, appointment: false, unread: true))
    }
}
