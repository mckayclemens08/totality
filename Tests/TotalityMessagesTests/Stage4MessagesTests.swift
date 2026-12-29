import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@Suite("Stage 4 — Messages, Voice, Search & Trickle ICE")
struct Stage4MessagesTests {
    @Test("D2 voice waveform math, formatting, speeds, and cancel/lock thresholds")
    func voiceMessageHelpers() {
        #expect(VoiceMessageMath.format(0) == "0:00")
        #expect(VoiceMessageMath.format(7.9) == "0:07")
        #expect(VoiceMessageMath.format(102.2) == "1:42")

        #expect(VoicePlaybackSpeed.one.next == .oneHalf)
        #expect(VoicePlaybackSpeed.oneHalf.next == .two)
        #expect(VoicePlaybackSpeed.two.next == .one)

        #expect(VoiceMessageMath.shouldCancel(horizontalTranslation: -80))
        #expect(!VoiceMessageMath.shouldCancel(horizontalTranslation: -40))
        #expect(VoiceMessageMath.shouldLock(verticalTranslation: -60))
        #expect(!VoiceMessageMath.shouldLock(verticalTranslation: -20))

        let bars = VoiceMessageMath.resample([0.2, 0.8, 0.5], count: 10)
        #expect(bars.count == 10)
        #expect(bars.allSatisfy { $0 >= 0.12 && $0 <= 1.0 })
    }

    @Test("D3 message word index searches offline, persists encrypted, and wipes on sign-out")
    func encryptedWordIndex() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("msg-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("index.sealed")
        let key = try ObjectKey(bytes: Data((0..<32).map { UInt8($0) }))
        let index = MessageWordIndex(fileURL: file, cipherKey: key)

        await index.index(
            roomID: "!room:usetotality.com",
            roomTitle: "Dana Whitfield",
            eventID: "$ev1",
            senderName: "Dana",
            text: "Trailhead gate code is 4417 on Saturday",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        await index.save()

        // Sealed on disk — plaintext words must never appear in the file.
        let disk = try Data(contentsOf: file)
        #expect(!disk.isEmpty)
        #expect(String(data: disk, encoding: .utf8)?.contains("4417") != true)

        // Reloading with the same key finds the message immediately.
        let reloaded = MessageWordIndex(fileURL: file, cipherKey: key)
        let hits = await reloaded.search("4417 saturday")
        #expect(hits.count == 1)
        #expect(hits[0].eventID == "$ev1")
        #expect(hits[0].roomID == "!room:usetotality.com")

        // Wipe removes memory + disk file.
        await reloaded.wipe()
        #expect(await reloaded.count == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("D4 trickle ICE packet round-trips and enforces 2-second initial gather cap")
    func trickleIceAndCap() throws {
        let callID = UUID()
        let packet = VoiceCandidatesPacket(
            callId: callID,
            candidates: [VoiceCandidate(candidate: "candidate:1 1 UDP 2122252543 10.0.0.2 50000 typ host", sdpMid: "0", sdpMLineIndex: 0)]
        )
        let json = try packet.encodedJSON()
        let decoded = VoiceCandidatesPacket.decode(json: json)
        #expect(decoded == packet)
        #expect(decoded?.callUUID == callID)

        // Malformed/empty packets rejected cleanly.
        #expect(VoiceCandidatesPacket.decode(json: "{}") == nil)

        // 2-second cap behavior: don't wait past initialWait if an SDP exists.
        #expect(!IceGatherPolicy.shouldSendSDP(isComplete: false, hasSDP: true, elapsed: 0.5))
        #expect(IceGatherPolicy.shouldSendSDP(isComplete: true, hasSDP: true, elapsed: 0.2))
        #expect(IceGatherPolicy.shouldSendSDP(isComplete: false, hasSDP: true, elapsed: 2.0))
        #expect(!IceGatherPolicy.shouldSendSDP(isComplete: true, hasSDP: false, elapsed: 3.0))
    }

    @Test("MSG-06 scheduled delete hides chat immediately and Undo restores it")
    @MainActor
    func delayedDeleteUndo() {
        let defaults = UserDefaults(suiteName: "stage4-msg-\(UUID().uuidString)")!
        defer { defaults.removePersistentDomain(forName: "stage4-msg-\(UUID().uuidString)") }
        let model = MessagesModel(account: { nil }, connector: nil, defaults: defaults)
        let chat = ChatSummary(id: "!chat1:usetotality.com", title: "Leo Marsh")

        model.scheduleDeleteChat(chat, defaults: defaults)
        #expect(model.pendingDeletedChats.contains(chat.id))
        #expect(model.undoDeleteChatInfo?.id == chat.id)

        model.undoDeleteChat(chat.id)
        #expect(!model.pendingDeletedChats.contains(chat.id))
        #expect(model.undoDeleteChatInfo == nil)
    }

    @Test("Stage 1/4 carry: missed-call alert opens call history entry directly")
    @MainActor
    func missedCallAlertOpensCallHistory() async {
        let model = MessagesModel(account: { nil }, connector: nil)
        model.phase = .ready
        model.chats = [ChatSummary(id: "!dm:usetotality.com", title: "Sam Okafor", otherPerson: "@sam:usetotality.com")]
        let callID = UUID().uuidString
        var openedCall: String?
        model.callHistoryLookup = { $0 == callID }
        model.openCallHistory = { openedCall = $0 }

        let target = NotificationTarget(module: .messages, kind: "call", item: "!dm:usetotality.com", call: callID)
        let result = await model.open(target, request: UUID())
        #expect(result == .opened)
        #expect(openedCall == callID)
        #expect(model.requestedChat == nil)
    }
}
