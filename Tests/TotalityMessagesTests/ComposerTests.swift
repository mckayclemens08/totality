import Foundation
import Testing
import CoreGraphics
@testable import TotalityMessages

@MainActor
struct ComposerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let content = Data("Uncoated paper, second proof".utf8)

    @Test func channelComposerAndSenderStayDistinctFromChatsAndThreads() {
        let channel = ChatPresentation(managed: true, thread: false)
        #expect(channel.prompt(title: "general") == "Message general")
        #expect(!channel.inlineSender)
        #expect(channel.quickCamera)
        #expect(ThreadActivity(count: 4, latest: nil).label == "4 replies")
        let chat = ChatPresentation(managed: false, thread: false)
        #expect(chat.prompt(title: "Dana") == "Message")
        #expect(!chat.inlineSender && chat.quickCamera)
        let thread = ChatPresentation(managed: true, thread: true)
        #expect(thread.prompt(title: "general") == "Reply")
        #expect(thread.inlineSender && !thread.quickCamera)
    }

    @Test func channelPinsMoveOutOfMoreOnlyWhenThereIsAPin() {
        #expect(ChannelPinLocation(count: 0) == .menu)
        #expect(ChannelPinLocation(count: 1) == .header)
    }

    @Test func fileCardCountsThePagesOfThisPDFOnly() throws {
        let id = UUID().uuidString
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 120, height: 120)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for _ in 0..<4 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        FilePages.note(data as Data, id: id)
        #expect(FilePages.detail(name: "Permit.pdf", id: id) == "PDF, 4 pages")
        #expect(FilePages.detail(name: "Permit.pdf", id: UUID().uuidString) == "PDF")
        #if DEBUG
        let permit = try #require(MessagesModel.sampleChannelMessages().first { $0.attachmentName == "Backcountry permit.pdf" })
        #expect(permit.body == "Backcountry permit")
        #expect(FilePages.detail(name: permit.attachmentName ?? "", id: permit.id) == "PDF, 4 pages")
        #endif
    }

    private func storedChannel() -> FakeChannel {
        let channel = FakeChannel()
        channel.composerStore = ComposerStore(directory: folder, storeKey: Data(UUID().uuidString.utf8))
        return channel
    }

    private func proof(_ chat: ChatModel, _ name: String = "Cover B.txt") throws -> DraftAttachment {
        let id = try #require(chat.delivery.add(name: name, data: content, kind: .file("text/plain")))
        return try #require(chat.delivery.items.first { $0.id == id })
    }

    @Test func encryptedDraftSurvivesReopeningAndStaysInItsRoomAndThread() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = FakeChannel()
        let store = ComposerStore(directory: folder, storeKey: Data(UUID().uuidString.utf8))
        channel.composerStore = store
        let chat = ChatModel(channel: channel)
        chat.draft = "The second cover looks sharper."
        let file = try proof(chat)
        channel.uploadAction = { _ in throw MessagesError.offline }
        await chat.sendAttachments([file.id], reply: nil)
        chat.close()

        let reopened = ChatModel(channel: channel)
        #expect(reopened.draft == chat.draft)
        #expect(try store.scoped(room: channel.id, thread: nil).payload(file.id) == content)
        #expect(reopened.delivery.waitingItems.map(\.id) == [file.id])
        #expect(ChatModel(channel: channel, threadRoot: "$proofs").draft.isEmpty)
        #expect(try store.scoped(room: "!studio", thread: nil).read("text") == nil)
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        for path in files where ["text", "index", file.id.uuidString].contains((path as NSString).lastPathComponent) {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(path))
            for plaintext in [Data(chat.draft.utf8), Data(file.name.utf8), content] {
                #expect(bytes.range(of: plaintext) == nil)
            }
        }
        channel.uploadAction = nil
        await reopened.sendAttachments([file.id], reply: nil)
        #expect(await reopened.send())
        let empty = ChatModel(channel: channel)
        #expect(empty.draft.isEmpty && empty.delivery.items.isEmpty)
    }

    @Test func retryOnlyFailedFileAndDiscardRemainingDraft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let chat = ChatModel(channel: channel)
        let files = try [proof(chat, "Paper stock.txt"), proof(chat), proof(chat, "Print schedule.txt")]
        channel.uploadAction = { upload in
            if case .file(_, "Cover B.txt", _) = upload { throw MessagesError.notEncrypted }
        }
        await chat.sendAttachments(files.map(\.id), reply: nil)
        #expect(chat.delivery.items.map(\.id) == [files[1].id, files[2].id])
        #expect(chat.delivery.items.first?.failure == MessagesError.notEncrypted.message)
        channel.uploadAction = nil
        await chat.sendAttachments([files[1].id], reply: nil)
        #expect(chat.delivery.items.map(\.id) == [files[2].id])
        chat.delivery.discard(files[2].id)
        #expect(chat.delivery.items.isEmpty)
    }

    @Test func cancelStopsTheBatchAndRetainsBytes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let chat = ChatModel(channel: channel)
        let file = try proof(chat)
        let next = try proof(chat, "Studio hours.txt")
        let (started, signal) = AsyncStream<Void>.makeStream()
        channel.uploadAction = { _ in
            signal.yield(())
            try await Task.sleep(for: .seconds(30))
        }
        let sending = Task { await chat.sendAttachments([file.id, next.id], reply: nil) }
        for await _ in started { break }
        #expect(chat.delivery.active == file.id)
        chat.delivery.cancel()
        await sending.value
        #expect(chat.delivery.active == nil)
        #expect(try channel.composerStore?.scoped(room: channel.id, thread: nil).payload(file.id) == content)
        #expect(chat.delivery.items.first?.failure == "Upload cancelled")
        #expect(chat.delivery.items.last?.failure == nil)
    }

    @Test func reopenedDraftClearsOnlyOnItsOwnSentEchoWithoutResending() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let chat = ChatModel(channel: channel)
        let file = try proof(chat)
        let other = try proof(chat)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (finish, release) = AsyncStream<Void>.makeStream()
        channel.uploadAction = { _ in
            signal.yield(())
            for await _ in finish { break }
            throw MessagesError.deliveryUnknown
        }
        let sending = Task { await chat.sendAttachments([file.id], reply: nil) }
        for await _ in started { break }
        // Read exactly what was persisted while the queue owned the send.
        let reopened = ChatModel(channel: channel)
        release.finish()
        await sending.value
        #expect(channel.uploadIDs == [file.id])
        func echo(_ id: UUID, own: Bool = true, state: ChatMessage.State = .sent) -> ChatMessage {
            var message = ChatMessage(id: own ? id.uuidString : "peer-copy", sender: own ? "me" : "peer",
                                      body: file.name, isOwn: own, time: Date(), state: state)
            message.uploadID = id
            return message
        }
        channel.startingMessages = [echo(file.id, state: .sending), echo(file.id, own: false), echo(UUID())]
        await reopened.start()
        defer { reopened.close() }
        for _ in 0..<100 where !reopened.loaded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reopened.loaded)
        #expect(reopened.delivery.items.first?.failure == "May have sent")
        channel.uploadAction = { _ in Issue.record("Queue-owned upload retried") }
        await reopened.sendAttachments([file.id], reply: nil)
        channel.publish?([echo(file.id)])
        for _ in 0..<100 where reopened.delivery.items.count > 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reopened.delivery.items.map(\.id) == [other.id])
        #expect(ChatModel(channel: channel).delivery.items.map(\.id) == [other.id])
        let store = try #require(reopened.delivery.store)
        #expect(try store.read(file.id.uuidString) == nil)
        #expect(try store.payload(other.id) == content)
        #expect(channel.uploadIDs == [file.id])
    }

    @Test func unconfirmedUploadIsDiscardOnlyEvenAfterReopening() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let chat = ChatModel(channel: channel)
        let file = try proof(chat)
        channel.uploadAction = { _ in throw MessagesError.deliveryUnknown }
        await chat.sendAttachments([file.id], reply: nil)
        let reopened = ChatModel(channel: channel)
        #expect(reopened.delivery.items.first?.failure == "May have sent")
        #expect(reopened.delivery.sendableItems.isEmpty)
        channel.uploadAction = { _ in Issue.record("Unconfirmed upload retried") }
        await reopened.sendAttachments([file.id], reply: nil)
        #expect(reopened.delivery.items.count == 1)
        reopened.delivery.discard(file.id)
        #expect(ChatModel(channel: channel).delivery.items.isEmpty)
    }

    @Test func disconnectRevokesPendingImportsAndDeletesRoomAndThreadDrafts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = FakeService(account: "studio", user: "studio", chats: [])
        service.composerStore = storedChannel().composerStore
        let messages = MessagesModel(account: { "studio" }, connector: { _ in service })
        await messages.connect()
        let chat = try await messages.open("!chat")
        chat.draft = "Proof for Monday"
        _ = try proof(chat)
        let thread = try #require(service.composerStore?.scoped(room: "!chat", thread: "$proof"))
        try thread.write(content, as: "text")
        #expect(FileManager.default.fileExists(atPath: folder.path))
        await messages.disconnect()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        chat.draft = "Late edit"
        chat.attachPhoto(content)
        #expect(chat.delivery.items.count == 1)
        #expect(throws: MessagesError.notSignedIn) { try thread.write(content, as: "text") }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func acknowledgementAfterCancelDoesNotStartNextAttachment() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let chat = ChatModel(channel: channel)
        let first = try proof(chat)
        let next = try proof(chat, "Next.txt")
        channel.uploadAction = { upload in
            if case .file(_, "Next.txt", _) = upload { Issue.record("Started next upload") }
            await chat.delivery.cancel()
            // The server acknowledged this upload despite cancellation.
        }
        await chat.sendAttachments([first.id, next.id], reply: nil)
        #expect(chat.delivery.items.map(\.id) == [next.id])
        #expect(chat.delivery.items.first?.failure == nil)
    }

    @Test func commandsAreExactAndNeverSentAsText() async {
        #expect(ComposerSlashCommand.suggestions(for: "/") == [.event, .task, .doc, .ask])
        #expect(ComposerSlashCommand.suggestions(for: "/u") == [])
        #expect(ChannelCommand.parse("/MUTE ") == .mute)
        #expect(ChannelCommand.parse("/unmute") == .unmute)
        #expect(ChannelCommand.parse(" \n /MuTe ") == .mute)
        #expect(ComposerSlashCommand.suggestions(for: "  /u") == [])
        for text in ["/pin", "/thread", "/ask", "/mute later", "Try /mute"] {
            #expect(ChannelCommand.parse(text) == nil)
        }
        let channel = FakeChannel()
        let chat = ChatModel(channel: channel)
        chat.manage(title: "#proofs")
        chat.draft = "  /mute"
        #expect(await chat.send() == false)
        #expect(channel.sent.isEmpty)
        let direct = ChatModel(channel: channel)
        direct.draft = "/mute"
        #expect(await direct.send() == false)
        #expect(channel.sent.isEmpty)
    }

    @Test func encryptionFailureRetainsTextUntilRetry() async throws {
        let service = FakeService(account: "studio", user: "studio", chats: [])
        let messages = MessagesModel(account: { "studio" }, connector: { _ in service })
        await messages.connect()
        let chat = try await messages.open("!chat")
        let channel = try #require(service.openedChannels.first)
        let checks = service.secretsSeen.count
        chat.draft = "Meet at the print table at eleven."
        channel.sendError = MatrixFailure.fromSDK("Missing room key").error
        #expect(await chat.send() == false)
        #expect(chat.sendFailure?.contains("encrypt") == true)
        #expect(channel.sent.isEmpty)
        channel.sendError = nil
        #expect(await chat.send())
        #expect(service.secretsSeen.count == checks + 1)
        #expect(channel.sent == ["Meet at the print table at eleven."])
        #expect(chat.sendFailure == nil)
    }
}

private actor InterruptedMediaStore {
    var attempts = 0
    var chunks: [String: Data] = [:]
    var sent: Data?

    func put(_ bytes: Data) throws -> String {
        attempts += 1
        if attempts == 2 { throw MessagesError.offline }
        let address = "mxc://usetotality.com/part\(attempts)"
        chunks[address] = bytes
        return address
    }

    func receive(_ attachment: ComposerUpload) throws {
        guard case .manifest(let data, "Field notes.pdf") = attachment else {
            throw MessagesError.failed("Expected a multipart file.")
        }
        sent = data
    }
}

extension ComposerTests {
    @Test func largeFileRetryReopensEncryptedCheckpointAndDeliversOnce() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let media = InterruptedMediaStore()
        channel.chunkAction = { try await media.put($0) }
        channel.uploadAction = { try await media.receive($0) }
        let chat = ChatModel(channel: channel)
        chat.delivery.sendsInParts = true
        let chunk = ResumableUploadPlan.defaultChunkSize
        let bytes = Data(repeating: 42, count: chunk) + Data(repeating: 13, count: chunk + 7)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("Field notes.pdf")
        try bytes.write(to: source)
        await chat.attachFile(source)
        try FileManager.default.removeItem(at: source)
        let id = try #require(chat.delivery.items.first?.id)
        await chat.sendAttachments([id], reply: nil)
        #expect(chat.delivery.waitingItems.first?.id == id)
        #expect(await media.sent == nil)
        let store = try #require(channel.composerStore).scoped(room: channel.id, thread: nil)
        let checkpoint = id.uuidString + ChatFileManifest.suffix
        #expect(try store.read(checkpoint) != nil)
        chat.close()

        let reopened = ChatModel(channel: channel)
        defer { reopened.close() }
        reopened.delivery.sendsInParts = true
        await reopened.sendAttachments([id], reply: nil)
        #expect(reopened.delivery.items.isEmpty)
        #expect(try store.read(checkpoint) == nil)
        #expect(await media.attempts == 4)
        let delivered = await media.sent
        let manifest = try #require(delivered)
        let chunks = await media.chunks
        let first = try #require(chunks["mxc://usetotality.com/part1"])
        #expect(first != Data(bytes.prefix(chunk)))
        let received = try await ChatFileManifest.download(manifest) { location in
            guard let part = chunks[location] else { throw MessagesError.offline }
            return part
        }
        #expect(received == bytes)
        do {
            _ = try await ChatFileManifest.download(manifest) { _ in first }
            Issue.record("A repeated chunk replaced another part of the file")
        } catch { /* A different chunk index must fail authentication. */ }
    }
}

private actor HalfwayInterruption: ChatChunkTransport {
    private(set) var attempts = 0
    func uploadSealedChunk(_ bytes: Data) async throws -> String {
        attempts += 1
        if attempts == 51 { throw MessagesError.offline }
        return "mxc://usetotality.com/part\(attempts)"
    }
}

extension ComposerTests {
    @Test func maximumFileResumesAfterFiftyAcknowledgedParts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try #require(storedChannel().composerStore)
        let transport = HalfwayInterruption()
        let id = UUID()
        let bytes = Data(repeating: 31, count: 100 * 1_048_576)
        do {
            _ = try await ChatFileManifest.prepare(bytes, id: id, store: store, transport: transport) { _ in }
            Issue.record("Expected signal loss after 50 MB")
        } catch MessagesError.offline {}
        let manifest = try await ChatFileManifest.prepare(bytes, id: id, store: store, transport: transport) { _ in }
        #expect(await transport.attempts == 101)
        let fields = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let parts = try #require(fields["locations"] as? [String])
        try #require(parts.count == 100)
        #expect(parts.first == "mxc://usetotality.com/part1")
        #expect(parts[50] == "mxc://usetotality.com/part52")
    }

    @Test func changedFileOfSameLengthCannotReuseOldChunks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        let store = try #require(channel.composerStore)
        let media = InterruptedMediaStore()
        channel.chunkAction = { try await media.put($0) }
        let id = UUID()
        let count = ResumableUploadPlan.defaultChunkSize + 1
        do {
            _ = try await ChatFileManifest.prepare(Data(repeating: 1, count: count), id: id,
                                                   store: store, transport: channel) { _ in }
            Issue.record("Expected interruption")
        } catch MessagesError.offline {}
        let replacement = Data(repeating: 2, count: count)
        let manifest = try await ChatFileManifest.prepare(replacement, id: id, store: store,
                                                          transport: channel) { _ in }
        let chunks = await media.chunks
        let received = try await ChatFileManifest.download(manifest) { location in
            guard let part = chunks[location] else { throw MessagesError.offline }
            return part
        }
        #expect(received == replacement)
        #expect(await media.attempts == 4)
    }
}

/// What reached the chat, whichever screen or launch sent it.
private actor Arrivals {
    private(set) var tries = 0
    private(set) var names: [String] = []
    private var isDown: Bool
    init(down: Bool = false) { isDown = down }
    func down(_ down: Bool) { isDown = down }
    func take(_ upload: ComposerUpload) throws {
        tries += 1
        if isDown { throw MessagesError.offline }
        guard case .file(_, let name, _) = upload else { throw MessagesError.failed("Expected a whole file.") }
        names.append(name)
    }
}

extension ComposerTests {
    private func connected(_ arrivals: Arrivals, store: ComposerStore, _ connection: Connection = .online) async -> (MessagesModel, FakeService) {
        let service = FakeService(account: "studio", user: "studio", chats: [])
        service.composerStore = store
        service.initialConnection = connection
        service.onOpen = { $0.uploadAction = { try await arrivals.take($0) } }
        let messages = MessagesModel(account: { "studio" }, connector: { _ in service })
        messages.fileRetryDelay = .milliseconds(5)
        await messages.connect()
        for _ in 0..<2000 where messages.connection != connection { await Task.yield() }
        return (messages, service)
    }

    private func until(_ done: () async -> Bool) async {
        for _ in 0..<2000 {
            if await done() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Item 8: versions people have now can't read a file sent in parts, so none is sent that way yet.
    @Test func aLargeFileGoesWholeForNow() async throws {
        #expect(!ResumableUploadPlan.sendsInParts)
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = storedChannel()
        channel.chunkAction = { _ in Issue.record("Sent in parts"); throw MessagesError.offline }
        let arrivals = Arrivals()
        channel.uploadAction = { try await arrivals.take($0) }
        let chat = ChatModel(channel: channel)
        let bytes = Data(repeating: 7, count: ResumableUploadPlan.defaultChunkSize * 2)
        let id = try #require(chat.delivery.add(name: "Field notes.pdf", data: bytes, kind: .file("application/pdf")))
        await chat.sendAttachments([id], reply: nil)
        #expect(await arrivals.names == ["Field notes.pdf"])
        #expect(chat.delivery.items.isEmpty)
    }

    @Test func filesPickedOfflineGoOnceByThemselvesAfterTheChatCloses() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let arrivals = Arrivals()
        let store = try #require(storedChannel().composerStore)
        let (messages, service) = await connected(arrivals, store: store, .offline)
        let chat = try await messages.open("!chat")
        let files = try [proof(chat, "Paper stock.txt"), proof(chat)]
        await chat.sendAttachments(files.map(\.id), reply: "$cover")
        #expect(await arrivals.tries == 0)
        #expect(chat.delivery.waitingItems.map(\.id) == files.map(\.id))
        // A later message doesn't pick them up a second time.
        #expect(chat.delivery.sendableItems.isEmpty)
        #expect(messages.outboxItems.map(\.title) == ["Paper stock.txt", "Cover B.txt"])
        chat.close()

        for _ in 0..<3 { service.connectionBecame(.online) }
        await until { messages.waitingFiles.isEmpty }
        #expect(await arrivals.names == ["Paper stock.txt", "Cover B.txt"])
        service.connectionBecame(.offline)
        service.connectionBecame(.online)
        await messages.drainFiles()
        #expect(await arrivals.tries == 2)
        #expect(try await messages.open("!chat").delivery.items.isEmpty)
        #expect(messages.outboxItems.isEmpty)
    }

    @Test func aFileWaitingWhenTheAppStopsGoesAfterTheNextLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let arrivals = Arrivals()
        let key = Data(UUID().uuidString.utf8)
        let (before, _) = await connected(arrivals, store: ComposerStore(directory: folder, storeKey: key), .offline)
        let chat = try await before.open("!chat")
        await chat.sendAttachments([try proof(chat).id], reply: nil)
        // Its name and chat aren't readable on disk.
        let list = try Data(contentsOf: folder.appendingPathComponent("waiting-files"))
        #expect(list.range(of: Data("Cover B".utf8)) == nil && list.range(of: Data("!chat".utf8)) == nil)

        let (after, _) = await connected(arrivals, store: ComposerStore(directory: folder, storeKey: key))
        await until { after.waitingFiles.isEmpty }
        #expect(await arrivals.names == ["Cover B.txt"])
    }

    @Test func aFileThatLostItsSignalTriesAgainAndARemovedOneNever() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let arrivals = Arrivals(down: true)
        let store = try #require(storedChannel().composerStore)
        let (messages, _) = await connected(arrivals, store: store)
        let chat = try await messages.open("!chat")
        let files = try [proof(chat, "Paper stock.txt"), proof(chat)]
        await chat.sendAttachments(files.map(\.id), reply: nil)
        #expect(chat.delivery.waitingItems.count == 2)
        await until { await arrivals.tries > 2 }
        await chat.delivery.settled()
        chat.delivery.discard(files[1].id)
        #expect(messages.waitingFiles.map(\.id) == [files[0].id])
        await arrivals.down(false)
        await until { messages.waitingFiles.isEmpty }
        #expect(await arrivals.names == ["Paper stock.txt"])
        // The open chat shows it went.
        #expect(chat.delivery.items.isEmpty)
    }

    /// Once the chat's own queue has it, that queue sends it again. Closing the chat mid-way doesn't start a second.
    @Test func closingTheChatLetsAFileFinishOnce() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let arrivals = Arrivals()
        let store = try #require(storedChannel().composerStore)
        let (messages, service) = await connected(arrivals, store: store)
        let (started, start) = AsyncStream<Void>.makeStream()
        let (signal, back) = AsyncStream<Void>.makeStream()
        service.onOpen = {
            $0.uploadAction = { upload in
                start.yield(())
                for await _ in signal { break }
                try await arrivals.take(upload)
            }
        }
        let chat = try await messages.open("!chat")
        let file = try proof(chat)
        let sending = Task { await chat.sendAttachments([file.id], reply: nil) }
        for await _ in started { break }
        chat.close()
        let reopened = try await messages.open("!chat")
        #expect(reopened.delivery.active == file.id)
        #expect(reopened.delivery.sendableItems.isEmpty)
        service.connectionBecame(.offline)
        service.connectionBecame(.online)
        await messages.drainFiles()
        back.yield(())
        await sending.value
        #expect(await arrivals.names == ["Cover B.txt"])
        #expect(reopened.delivery.items.isEmpty)
    }

    /// Item 9: what a locked recording becomes when Totality leaves the screen.
    @Test func aKeptRecordingWaitsUnsentInItsChat() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let arrivals = Arrivals()
        let store = try #require(storedChannel().composerStore)
        let (messages, _) = await connected(arrivals, store: store)
        let chat = try await messages.open("!chat")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        try content.write(to: url)
        chat.keepRecording(url, duration: 42, waveform: [0.2, 0.9])
        #expect(!FileManager.default.fileExists(atPath: url.path))
        chat.close()
        await messages.drainFiles()
        #expect(await arrivals.tries == 0)
        let reopened = try await messages.open("!chat")
        let kept = try #require(reopened.delivery.sendableItems.first)
        #expect(kept.isVoice && kept.displayName == "Voice message, 0:42")
        await reopened.sendAttachments([kept.id], reply: nil)
        #expect(await arrivals.names == [kept.name])
    }
}
