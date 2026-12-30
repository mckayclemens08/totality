import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@Suite("Stage 4 — Messages, Voice, Search & Trickle ICE")
struct Stage4MessagesTests {
    #if DEBUG
    @MainActor @Test func populatedChatListKeepsDraftOutOfSnapshots() async {
        let suite = "stage4-list-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MessagesModel(account: { nil }, connector: nil, defaults: defaults)
        model.applyDebugSample()
        let rows = ChatPlacement.arrange(model.filtered(""), pinned: model.pinnedRooms(defaults), archived: [], muted: []).main
        #expect(rows.count == 6)
        #expect(rows.first?.id == "sample-priya")
        model.setRoomPinned("sample-dana", true, defaults: defaults)
        #expect(model.pinnedRooms(defaults).contains("sample-dana"))
        #expect(ChatPlacement.pinned(defaults).isEmpty)
        #expect(rows.contains { $0.isChannel })
        #expect(model.messageRequests.count == 1 && model.requests.count == 1, "one from a person and one from a group")
        #expect(model.draftPreviews["sample-leo"] == "see you at")
        #expect(model.filtered("see you at").isEmpty)
        model.markRoomRemoved("sample-leo")
        #expect(model.draftPreviews.isEmpty)
        model.updateDraftPreview("sample-dana", text: "Later")
        await model.disconnect()
        #expect(model.draftPreviews.isEmpty)
    }
    #endif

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

    @Test("CALL-01 the invitation waits two seconds at most")
    func gatherCap() {
        // 2-second cap behavior: don't wait past initialWait if an SDP exists.
        #expect(!IceGatherPolicy.shouldSendSDP(isComplete: false, hasSDP: true, elapsed: 0.5))
        #expect(IceGatherPolicy.shouldSendSDP(isComplete: true, hasSDP: true, elapsed: 0.2))
        #expect(IceGatherPolicy.shouldSendSDP(isComplete: false, hasSDP: true, elapsed: 2.0))
        #expect(!IceGatherPolicy.shouldSendSDP(isComplete: true, hasSDP: false, elapsed: 3.0))
        #expect(IceGatherPolicy.nextPoll(after: .milliseconds(1200)) == .milliseconds(100))
        #expect(IceGatherPolicy.nextPoll(after: .milliseconds(1983)) == .milliseconds(17))
        #expect(IceGatherPolicy.nextPoll(after: .seconds(2)) == nil)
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
        model.callHistoryLookup = { $0 == "!dm:usetotality.com" && $1 == callID }
        model.openCallHistory = { openedCall = $0 }

        let target = NotificationTarget(module: .messages, kind: "call", item: "!dm:usetotality.com", call: callID)
        let result = await model.open(target, request: UUID())
        #expect(result == .opened)
        #expect(openedCall == callID)
        #expect(model.requestedChat == nil)
    }

    @MainActor @Test func missedCallWaitsForMatchingHistoryWithoutMessagesConnection() async {
        let model = MessagesModel(account: { "test_account1" }, connector: nil)
        let router = AlertRouter()
        router.register(model)
        router.activate(owner: "test_account1")
        let id = UUID()
        let target = MessagesPushWords.missedCall(from: "Sam Okafor", room: "!dm", call: id, date: Date()).target
        var selected: String?
        var presentations: [String] = []
        model.openCallHistory = { selected = $0 }
        model.callHistoryLookup = { room, call in room == "!other" && UUID(uuidString: call) == id }
        router.onPresent = { destination in
            if model.targetsCallHistory(destination) { presentations.append(selected ?? "waiting") }
        }
        router.request(target)
        let initial = await router.resolveNow()
        #expect(initial == .notHere)
        #expect(selected == nil)
        model.callHistoryLookup = { room, call in room == "!dm" && UUID(uuidString: call) == id }
        await router.retry(module: .messages)
        #expect(router.current == nil)
        #expect(presentations == ["waiting", id.uuidString.lowercased()])
        #expect(model.requestedChat == nil)
    }

    @Test func aBurstOfRoutesArrivesWholeAndInSmallNotes() throws {
        let id = UUID()
        for size in [10, 1900] {
            let routes = (0..<71).map { index in
                VoiceCandidate(candidate: "candidate:\(index) " + String(repeating: "a", count: size),
                               sdpMid: "audio", sdpMLineIndex: 0)
            }
            var received: [VoiceCandidate] = []
            for signal in VoiceSignal.carrying(routes + [VoiceCandidate(candidate: "junk", sdpMid: nil, sdpMLineIndex: 0)], call: id) {
                let (format, payload) = try SentNote(signal).formatted
                #expect(payload.utf8.count < 24_000)
                let decoded = try #require(VoiceSignal(type: format, payload: payload))
                #expect(decoded.id == id)
                received += try #require(decoded.routes)
            }
            #expect(received == routes)
        }
    }

    /// Item 6: later routes must ring nothing and end nothing on a phone with the version people have today. The two
    /// halves below are that version's own code, from `VoiceSignal`, `NotificationService` and `VoiceCalls` as released.
    @Test func laterRoutesAreSilentOnTheReleasedVersion() throws {
        struct Released: Decodable {
            enum Kind: String, Decodable { case invite, answer, end, decline }
            let id: UUID
            let kind: Kind
            let sdp: String?
            init?(type: String, payload: String) {
                guard type == "app.totality.voice.v1", payload.utf8.count < 24_000,
                      let signal = try? JSONDecoder().decode(Released.self, from: Data(payload.utf8)) else { return nil }
                self = signal
            }
        }
        let route = VoiceCandidate(candidate: "candidate:1 1 UDP 2122252543 10.0.0.2 50000 typ host", sdpMid: "0", sdpMLineIndex: 0)
        let signals = VoiceSignal.carrying(Array(repeating: route, count: 40), call: UUID())
        #expect(signals.count == 2)
        for signal in signals {
            let sent = try SentNote(signal)
            #expect(sent.msgtype == "m.notice")
            let (format, payload) = sent.formatted
            // Its alerts: anything it reads that isn't an invitation is shown without a sound.
            let read = try #require(Released(type: format, payload: payload))
            #expect(read.kind != .invite)
            // Its calls: an answer without a description is passed over, and nothing ends or declines.
            #expect(read.kind == .answer && read.sdp == nil)
        }
        // A step of a call is still a step, with no routes in it.
        let answer = try SentNote(VoiceSignal(id: UUID(), kind: .answer, sdp: "v=0")).formatted
        #expect(VoiceSignal(type: answer.type, payload: answer.payload)?.routes == nil)
        // Routes hidden in another step aren't taken.
        let odd = #"{"id":"\#(UUID().uuidString)","kind":"end","candidates":[{"candidate":"candidate:1","sdpMLineIndex":0}]}"#
        #expect(VoiceSignal(type: VoiceSignal.messageType, payload: odd) == nil)
    }

    @Test func waitingRoutesAreLimited() {
        func route(_ n: Int) -> VoiceCandidate { VoiceCandidate(candidate: "candidate:\(n)", sdpMid: nil, sdpMLineIndex: 0) }
        var waiting = WaitingRoutes()
        let real = UUID()
        for n in 0..<300 { waiting.add([route(n)], for: real) }
        for _ in 0..<(WaitingRoutes.mostCalls - 1) { waiting.add([route(0)], for: UUID()) }
        #expect(waiting.take(real) == (0..<WaitingRoutes.mostRoutes).map(route))
        #expect(waiting.take(real).isEmpty)
        waiting.add([route(1)], for: real)
        for _ in 0..<WaitingRoutes.mostCalls { waiting.add([route(0)], for: UUID()) }
        #expect(waiting.take(real).isEmpty)
    }

    @MainActor @Test func aRelayPassIsAskedForEarlyAndUsedAgain() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let passes = RelayPasses(now: { clock })
        let asked = Counter()
        let relay = CallRelay(urls: ["turn:relay.example"], username: "u", credential: "c")
        let (gate, open) = AsyncStream<Void>.makeStream()
        let expires = clock.addingTimeInterval(7200)
        // Ringing asks. Answering before the reply waits only its limit, and calls without a relay.
        passes.ask(for: "test_account2") {
            await asked.add()
            for await _ in gate { break }
            return .init(relays: [relay], expires: expires)
        }
        #expect(await passes.relays(for: "test_account2", within: .milliseconds(20)).isEmpty)
        #expect(await passes.relays(for: "test_account1", within: .milliseconds(20)).isEmpty)
        // The late reply is kept, for this call or the next.
        open.yield(())
        #expect(await passes.relays(for: "test_account2", within: .seconds(30)) == [relay])
        for _ in 0..<1000 where await passes.relays(for: "test_account2", within: .zero).isEmpty { await Task.yield() }
        clock.addTimeInterval(7200 - RelayPasses.leastLeft)
        passes.ask(for: "test_account2") { await asked.add(); return nil }
        #expect(await passes.relays(for: "test_account2", within: .zero) == [relay])
        #expect(await asked.count == 1)
        // Shortly before it runs out, it's asked for again.
        clock.addTimeInterval(1)
        #expect(await passes.relays(for: "test_account2", within: .zero).isEmpty)
        let fresh = CallRelay(urls: ["turn:relay2.example"], username: "u", credential: "c")
        let later = clock.addingTimeInterval(7200)
        passes.ask(for: "test_account2") { await asked.add(); return .init(relays: [fresh], expires: later) }
        #expect(await passes.relays(for: "test_account2", within: .seconds(30)) == [fresh])
        #expect(await asked.count == 2)
        // It goes with the account.
        passes.forget()
        #expect(await passes.relays(for: "test_account2", within: .zero).isEmpty)
    }
}

private actor Counter {
    private(set) var count = 0
    func add() { count += 1 }
}

/// A signal exactly as it's handed to the chat.
private struct SentNote: Decodable {
    let msgtype: String
    let format: String
    let formatted_body: String
    init(_ signal: VoiceSignal) throws { self = try JSONDecoder().decode(Self.self, from: Data(signal.note().utf8)) }
    var formatted: (type: String, payload: String) { (format, formatted_body) }
}

extension Stage4MessagesTests {
    @MainActor @Test func placementAndSearchFollowTheChatList() async throws {
        let suite = "placement-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let chat = ChatSummary(id: "!trail", title: "Trail Crew", unread: 2)
        let service = FakeService(account: "test_account1", user: "test_account1", chats: [chat])
        let model = MessagesModel(account: { "test_account1" }, connector: { _ in service }, defaults: defaults)
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        await model.setRead(chat, read: true, defaults: defaults)
        #expect(service.actions.contains("read !trail"))
        #expect(model.filtered("").first?.unread == 0)
        await model.setRead(chat, read: false, defaults: defaults)
        #expect(model.filtered("").first?.unread == 1)
        func hit(_ room: String, _ id: String, expiry: Date? = nil) -> MessageSearchResult {
            .init(roomID: room, roomTitle: chat.title, eventID: id, senderName: "test_account2",
                  snippet: "Meet at the trailhead", timestamp: Date(), expiresAt: expiry)
        }
        service.searchHits = [hit(chat.id, "$live"), hit(chat.id, "$expired", expiry: .distantPast), hit("!other", "$hidden")]
        let results = await model.searchMessageWords("trailhead")
        #expect(results.map(\.eventID) == ["$live"])
        #expect(service.actions.contains("search trailhead"))
        model.scheduleDeleteChat(chat, defaults: defaults, delay: .zero)
        for _ in 0..<100 where !model.pendingDeletedChats.isEmpty { await Task.yield() }
        #expect(ChatPlacement.deleted(defaults).contains(chat.id))
        #expect(model.filtered("").isEmpty)
        #expect(await model.searchMessageWords("trailhead").isEmpty)
        #expect(!service.actions.contains("leave !trail"))
        ChatPlacement.restoreActive([chat], defaults: defaults)
        #expect(model.filtered("").isEmpty)
        ChatPlacement.restoreActive([ChatSummary(id: chat.id, title: chat.title, lastActivity: .distantFuture)], defaults: defaults)
        #expect(model.filtered("").count == 1)
        await model.disconnect()
    }

    @MainActor @Test func laterSearchPagesReplaceRedactionsAndFilterExpiredHits() async throws {
        let room = ChatSummary(id: "!camp", title: "Camp")
        let service = FakeService(account: "test_account1", user: "test_account1", chats: [room])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ComposerStore(directory: directory, storeKey: Data(repeating: 7, count: 32))
        service.composerStore = store
        try store.scoped(room: room.id, thread: nil).write(Data("Bring layers".utf8), as: "text")
        let model = MessagesModel(account: { "test_account1" }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        await model.loadDraftPreview(room.id)
        #expect(model.draftPreviews[room.id] == "Bring layers")
        func match(_ id: String, expires: Date? = nil) -> MessageSearchResult {
            .init(roomID: room.id, roomTitle: room.title, eventID: id, senderName: "test_account2",
                  snippet: "Meet at camp", timestamp: Date(), expiresAt: expires)
        }
        let older = match("$older")
        service.searchPages = [
            1: MessageSearchPage(results: [match("$redacted")], hasMore: true),
            2: MessageSearchPage(results: [older, older, match("$expired", expires: .distantPast)])
        ]
        let first = await model.searchPage("camp", through: 1)
        #expect(first.hasMore)
        #expect(first.results.map(\.eventID) == ["$redacted"])
        let second = await model.searchPage("camp", through: 2)
        #expect(!second.hasMore)
        #expect(second.results == [older])
        #expect(service.actions.contains("page 2 camp"))
        model.markRoomRemoved(room.id)
        #expect(await model.searchPage("camp", through: 2).results.isEmpty)
        #expect(model.draftPreviews.isEmpty)
        await model.disconnect()
    }

    @MainActor @Test func newActivityDuringUndoKeepsChatVisible() async throws {
        let suite = "delete-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MessagesModel(account: { "test_account1" }, connector: nil, defaults: defaults)
        let chat = ChatSummary(id: "!walk", title: "Morning walk", lastActivity: .distantPast)
        model.chats = [chat]
        model.scheduleDeleteChat(chat, defaults: defaults, delay: .zero)
        model.chats = [ChatSummary(id: chat.id, title: chat.title, lastActivity: .distantFuture)]
        for _ in 0..<100 where !model.pendingDeletedChats.isEmpty { await Task.yield() }
        #expect(model.undoDeleteChatInfo == nil)
        #expect(model.filtered("").first?.id == chat.id)
        #expect(!ChatPlacement.deleted(defaults).contains(chat.id))
    }

    @MainActor @Test func searchTapChecksAccessAndExpiryAgain() async throws {
        let room = ChatSummary(id: "!walk", title: "Morning walk")
        let service = FakeService(account: "test_account1", user: "test_account1", chats: [room])
        let model = MessagesModel(account: { "test_account1" }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        let now = Date()
        let hit = MessageSearchResult(roomID: room.id, roomTitle: room.title, eventID: "$gate",
                                      senderName: "test_account2", snippet: "Meet at the gate",
                                      timestamp: now, expiresAt: now.addingTimeInterval(1))
        #expect(model.openSearchHit(hit, now: now.addingTimeInterval(1)) == nil)
        #expect(model.searchTarget == nil)
        #expect(model.openSearchHit(hit, now: now) == room.id)
        #expect(model.searchTarget?.event == hit.eventID)
        model.searchTarget = nil
        model.markRoomRemoved(room.id)
        #expect(model.openSearchHit(hit, now: now) == nil)
        #expect(model.searchTarget == nil)
        await model.disconnect()
    }

    @MainActor @Test func failedFourthPinKeepsAllThree() async throws {
        let channel = FakeChannel()
        let rows = (1...4).map { number in
            ChatMessage(id: "row\(number)", sender: "test_account2", body: "Gate \(number)",
                        isOwn: false, time: Date(), matrixEventID: "$gate\(number)")
        }
        channel.startingMessages = rows
        for number in 1...3 { try await channel.setPin("$gate\(number)", pinned: true) }
        let model = ChatModel(channel: channel)
        defer { model.close() }
        await model.start()
        for _ in 0..<100 where model.pins.count != 3 { await Task.yield() }
        try #require(model.pins.count == 3)
        channel.failSending = true
        await model.setPin(rows[3], pinned: true)
        #expect(model.pinUpdateFailed)
        let saved = try await channel.loadPins()
        #expect(saved.targets == ["$gate3", "$gate2", "$gate1"])
    }

    @MainActor @Test func ordinaryChatObservesPinsAndReplacesOldest() async throws {
        let channel = FakeChannel()
        let rows = (1...4).map { n in
            ChatMessage(id: "row\(n)", sender: "test_account2", body: "Meet at gate \(n)",
                        isOwn: false, time: Date(), matrixEventID: "$gate\(n)")
        }
        channel.startingMessages = rows
        let model = ChatModel(channel: channel)
        defer { model.close() }
        await model.start()
        for _ in 0..<100 where !model.canManagePins || model.messages.isEmpty { await Task.yield() }
        try #require(model.canManagePins)
        try await channel.setPin("$gate1", pinned: true)
        for _ in 0..<100 where model.pins.isEmpty { await Task.yield() }
        #expect(model.isPinned(rows[0]))
        for row in rows.dropFirst() {
            await model.setPin(row, pinned: true)
            for _ in 0..<100 where !model.isPinned(row) { await Task.yield() }
        }
        #expect(model.pins.compactMap(\.matrixEventID) == ["$gate4", "$gate3", "$gate2"])
        #expect(!model.isPinned(rows[0]))
    }

    @MainActor @Test func cancellationInvalidatesOnlyTheOutstandingPermissionRequest() async {
        var resume: CheckedContinuation<Bool, Never>?
        var attempts = 0
        let recorder = VoiceRecorder {
            attempts += 1
            if attempts > 1 { return false }
            return await withCheckedContinuation { resume = $0 }
        }
        let first = Task { await recorder.start() }
        while resume == nil { await Task.yield() }
        recorder.cancel()
        resume?.resume(returning: true)
        await first.value
        #expect(!recorder.isRecording)
        #expect(!recorder.permissionDenied)
        await recorder.start()
        #expect(recorder.permissionDenied)
    }

    @MainActor @Test func voiceSendStagesOnlyTheRecordingAndCleansUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = FakeChannel()
        channel.composerStore = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        let model = ChatModel(channel: channel)
        defer { model.close() }
        let url = directory.appendingPathComponent("recording.m4a")
        try Data([1, 2, 3]).write(to: url)
        await model.sendRecording(url, duration: 42, waveform: [0.2, 0.9], reply: nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let name = try #require(channel.uploaded.first)
        let metadata = try #require(VoiceAttachmentMeta.parse(name))
        #expect(metadata.duration == 42)
        #expect(metadata.waveform.first != metadata.waveform.last)
    }

    /// Only this app's own shape and size of routes is taken from a chat.
    @Test func routesFromTheChatAreChecked() throws {
        func decode(_ count: Int, sdp: String? = nil, candidate: String = "candidate:1 1 UDP 1 192.0.2.1 5000 typ host") throws -> VoiceSignal? {
            var raw: [String: Any] = ["id": UUID().uuidString, "kind": "answer", "candidates": Array(
                repeating: ["candidate": candidate, "sdpMid": "0", "sdpMLineIndex": 0] as [String: Any], count: count)]
            raw["sdp"] = sdp
            return VoiceSignal(type: VoiceSignal.messageType, payload: String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self))
        }
        #expect(try decode(1)?.routes?.count == 1)
        #expect(try decode(32)?.routes?.count == 32)
        #expect(try decode(33) == nil)
        #expect(try decode(0) == nil)
        #expect(try decode(1, sdp: "v=0") == nil)
        #expect(try decode(1, candidate: "nonsense") == nil)
        #expect(try decode(1, candidate: "candidate:1\r\na=x") == nil)
    }
}

extension Stage4MessagesTests {
    @Test func interruptedChunksContinueAtLastAcknowledgement() async throws {
        let bytes = Data("Meet at the north trailhead".utf8)
        let key = try ObjectKey(bytes: Data((0..<32).map { UInt8($0) }))
        var plan = ResumableUploadPlan(totalBytes: bytes.count, chunkSize: 8)
        let uploadID = plan.uploadID
        var received = Data()
        do {
            try await ResumableUploader.upload(data: bytes, plan: &plan, key: key) { index, offset, sealed in
                if offset == 8 { throw URLError(.networkConnectionLost) }
                let id = ResumableUploader.chunkObjectID(uploadID: uploadID, index: index)
                received.append(try ContentCipher.open(sealed, key: key, objectID: id))
            }
            Issue.record("Expected an interrupted upload")
        } catch let error as URLError {
            #expect(error.code == .networkConnectionLost)
        }
        #expect(plan.acknowledgedOffset == 8)
        try await ResumableUploader.upload(data: bytes, plan: &plan, key: key) { index, offset, sealed in
            #expect(offset == received.count)
            let id = ResumableUploader.chunkObjectID(uploadID: uploadID, index: index)
            received.append(try ContentCipher.open(sealed, key: key, objectID: id))
        }
        #expect(plan.isComplete)
        #expect(received == bytes)
    }

    @Test func selectionOnlyOffersReadableWords() {
        let message = ChatMessage(id: "row", sender: "test_account2", body: "Gate code 4417",
                                  isOwn: false, time: Date())
        #expect(message.copyableText == "Gate code 4417")
        let deleted = ChatMessage(id: "row", sender: message.sender, body: message.body,
                                  isOwn: false, time: message.time, kind: .deleted)
        #expect(deleted.copyableText == nil)
    }
}

extension Stage4MessagesTests {
    @MainActor @Test func displayedSearchWakesOnRedactionWithoutAnotherKeystroke() async throws {
        let room = ChatSummary(id: "!camp", title: "Camp")
        let service = FakeService(account: "test_account1", user: "test_account1", chats: [room])
        let model = MessagesModel(account: { "test_account1" }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let hit = MessageSearchResult(roomID: room.id, roomTitle: room.title, eventID: "$camp",
                                      senderName: "test_account2", snippet: "Meet at camp", timestamp: Date())
        service.searchPages[1] = MessageSearchPage(results: [hit], watch: MessageSearchWatch(changes: changes, cancel: {}))
        let displayed = await model.searchPage("camp", through: 1)
        #expect(displayed.results == [hit])
        service.searchPages[1] = MessageSearchPage()
        signal.yield(())
        signal.finish()
        #expect(await displayed.waitForChange())
        let refreshed = await model.searchPage("camp", through: 1)
        #expect(refreshed.results.isEmpty)
        #expect(await refreshed.waitForChange() == false)
        await model.disconnect()
    }
}

extension Stage4MessagesTests {
    @MainActor @Test func liftingBeforePermissionReturnsInvalidatesStart() async {
        var response: CheckedContinuation<Bool, Never>?
        let recorder = VoiceRecorder {
            await withCheckedContinuation { response = $0 }
        }
        let start = Task { await recorder.start() }
        while response == nil { await Task.yield() }
        if case .dismiss = recorder.release(horizontalTranslation: 0) {} else {
            Issue.record("A quick lift must dismiss the pending recording")
        }
        response?.resume(returning: false)
        await start.value
        #expect(!recorder.permissionDenied)
        #expect(!recorder.isRecording)
        #expect(!recorder.isLocked)
    }

    @MainActor @Test func lockedLiftKeepsControlsAndSlideCancels() {
        let recorder = VoiceRecorder(permission: { false })
        recorder.lock()
        if case .keepOpen = recorder.release(horizontalTranslation: 0) {} else {
            Issue.record("Hands-free needs explicit Send or Cancel")
        }
        #expect(recorder.isLocked)
        if case .dismiss = recorder.release(horizontalTranslation: VoiceMessageMath.cancelDragThreshold) {} else {
            Issue.record("Sliding left must cancel even when locked")
        }
        #expect(!recorder.isLocked)
    }
}

extension Stage4MessagesTests {
    @MainActor @Test func stoppingOrChoosingAnotherVoiceInvalidatesPendingPlayback() {
        let player = VoicePlaybackController()
        let first = player.beginPlayback()
        let next = player.beginPlayback()
        #expect(!player.accepts(first))
        #expect(player.accepts(next))
        player.stop()
        #expect(!player.accepts(next))
        #expect(player.activeID == nil)
    }
}

extension Stage4MessagesTests {
    @MainActor @Test func leavingTheAppKeepsOnlyALockedRecordingAndTheScreenStaysOnMeanwhile() async throws {
        var awake: [Bool] = []
        let recorder = VoiceRecorder(permission: { true }, keepAwake: { awake.append($0) }, microphone: { try PretendMicrophone($0) })
        await recorder.start()
        #expect(recorder.isRecording && awake == [true])
        recorder.lock()
        let kept = try #require(recorder.leaveScreen())
        #expect(awake == [true, false])
        #expect(!recorder.isRecording && !recorder.isLocked)
        #expect(kept.duration == 12)
        #expect(try Data(contentsOf: kept.url) == PretendMicrophone.sound)
        try FileManager.default.removeItem(at: kept.url)

        // Held, not locked: it goes, and leaves no file.
        var file: URL?
        let held = VoiceRecorder(permission: { true }, keepAwake: { awake.append($0) }, microphone: { file = $0; return try PretendMicrophone($0) })
        await held.start()
        #expect(held.leaveScreen() == nil)
        #expect(awake == [true, false, true, false])
        #expect(!FileManager.default.fileExists(atPath: try #require(file).path))
    }
}

@MainActor private final class PretendMicrophone: VoiceMicrophone {
    static let sound = Data("twelve seconds".utf8)
    let currentTime: TimeInterval = 12
    private(set) var isRecording = false
    init(_ url: URL) throws { try Self.sound.write(to: url) }
    func record(forDuration duration: TimeInterval) -> Bool { isRecording = true; return true }
    func stop() { isRecording = false }
    func updateMeters() {}
    func averagePower(forChannel channel: Int) -> Float { -20 }
}

@MainActor private final class SilentPlayer: VoicePlayer {
    var currentTime: TimeInterval = 0
    let duration: TimeInterval = 20
    var rate: Float = 1
    var plays = true
    private(set) var isPlaying = false
    func play() -> Bool { isPlaying = plays; return plays }
    func pause() { isPlaying = false }
    func stop() { isPlaying = false }
}

extension Stage4MessagesTests {
    /// Item 11: one thing plays at a time, and the small player is the app's one.
    @MainActor @Test func aVoiceMessagePausesMusicAndUsesTheSharedPlayer() {
        let focus = AudioTransportCoordinator()
        var musicPaused = 0
        focus.registerPauseHandler(for: .player) { musicPaused += 1 }
        let music = NowPlayingSummary(module: .player, title: "Harbor", badge: .uploaded, isPlaying: true)
        focus.claimFocus(for: .player, summary: music)
        let sound = SilentPlayer()
        let voice = VoicePlaybackController(open: { _, _ in sound })
        voice.audioFocus = focus
        voice.play(Data([1]), request: voice.beginPlayback(), id: "$voice", room: "!dana", title: "Dana", waveform: [])
        #expect(musicPaused == 1 && sound.isPlaying && voice.activeRoom == "!dana")
        #expect(focus.summary?.module == .messages && focus.summary?.title == "Dana" && focus.summary?.isPlaying == true)

        // Its own chat has the controls; anywhere else the small player does.
        #expect(!voice.hasControlsOnScreen)
        voice.show("!dana")
        #expect(voice.hasControlsOnScreen)
        voice.hide("!dana")
        #expect(!voice.hasControlsOnScreen)

        focus.perform(.togglePlayPause)
        #expect(!sound.isPlaying && focus.summary?.isPlaying == false)
        focus.perform(.togglePlayPause)
        #expect(sound.isPlaying)
        // Music started again pauses the voice message.
        focus.claimFocus(for: .player, summary: music)
        #expect(!sound.isPlaying && !voice.isPlaying && focus.summary?.module == .player)

        voice.toggleCurrent()
        #expect(focus.summary?.module == .messages && musicPaused == 2)
        focus.perform(.stop)
        #expect(focus.summary == nil && voice.activeID == nil)

        // One that can't play leaves nothing behind.
        sound.plays = false
        voice.play(Data([1]), request: voice.beginPlayback(), id: "$voice", room: "!dana", title: "Dana", waveform: [])
        #expect(voice.activeID == nil && focus.activeModule == nil)
    }

    /// Item 15: matches stay up while the search looks again, and name people rather than addresses.
    @MainActor @Test func searchResultsStayWhileAnotherChatChanges() async throws {
        let room = ChatSummary(id: "!dana", title: "Dana Whitfield")
        let service = FakeService(account: "test_account1", user: "test_account1", chats: [room])
        let model = MessagesModel(account: { "test_account1" }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        let hit = MessageSearchResult(roomID: room.id, roomTitle: room.title, eventID: "$camp",
                                      senderName: "@dana_w:example.com", snippet: "camp stove", timestamp: Date())
        let (changes, changed) = AsyncStream<Void>.makeStream()
        service.searchPages[1] = MessageSearchPage(results: [hit], watch: MessageSearchWatch(changes: changes, cancel: {}))
        let search = MessageWordSearch()
        let ask = MessageWordSearch.Request(words: "stove", depth: 1, again: 0, chats: model.searchedChats)
        let first = Task { await search.run(ask, in: model) }
        for _ in 0..<200 where search.results.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(search.results.map(\.id) == [hit.id])
        #expect(!model.senderName(of: hit).contains("@") && !model.senderName(of: hit).contains(":"))

        // A chat changing doesn't start the search over, and looking again leaves what's there.
        #expect(model.searchedChats == ask.chats)
        changed.yield()
        try await Task.sleep(for: .milliseconds(30))
        #expect(search.results.map(\.id) == [hit.id])
        first.cancel()

        // New words clear the old matches at once.
        service.searchPages[1] = MessageSearchPage()
        await search.run(.init(words: "tent", depth: 1, again: 0, chats: ask.chats), in: model)
        #expect(search.results.isEmpty)
        await model.disconnect()
    }
}
