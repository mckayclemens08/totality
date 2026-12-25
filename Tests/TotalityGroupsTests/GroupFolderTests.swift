import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// A library with folders in it, as the Reader and Google Drive give them.
private actor Shelf: ReaderAttachmentSource {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.file]
    let pages: [UUID: ReaderPage]
    var missing: Set<String> = []
    private(set) var copies: [URL] = []

    init(_ pages: [UUID: ReaderPage], missing: Set<String> = []) {
        self.pages = pages
        self.missing = missing
    }

    func mailAttachments() -> [ReaderAttachment] { [] }
    func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) throws -> Data { throw ReaderAttachmentError.missing }
    func page(in folder: ReaderPlace?) throws -> ReaderPage {
        guard let folder, let page = pages[folder.id] else { throw ReaderAttachmentError.missing }
        return page
    }
    func copy(_ item: ReaderAttachment) throws -> URL {
        guard !missing.contains(item.filename) else { throw ReaderAttachmentError.missing }
        let place = try ReaderCopies.place(named: item.filename)
        try Data(item.filename.utf8).write(to: place)
        copies.append(place)
        return place
    }

    static func file(_ name: String) -> ReaderAttachment {
        let id = UUID()
        return ReaderAttachment(
            ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: name)),
            filename: name, mimeType: "application/pdf", detail: "PDF", byteCount: name.utf8.count
        )
    }
}

private actor Counter {
    private var count = 0
    func next() -> Int { count += 1; return count }
}

@MainActor
@Suite("Folders in a group's Docs")
struct GroupFolderTests {
    private let trip = ReaderPlace(id: UUID(), title: "Uintas trip")
    /// As one in Google Drive, which the Reader finds by where it is.
    private let maps = ReaderPlace(id: UUID(), title: "Maps", origin: "drive/maps")

    private func shelf(missing: Set<String> = []) -> Shelf {
        Shelf([
            trip.id: ReaderPage(folders: [maps], files: ["Gear list.pdf", "Permit.pdf", "Meals.pdf"].map(Shelf.file)),
            // Holds itself, as a folder in Google Drive can.
            maps.id: ReaderPage(folders: [maps], files: ["Highline.pdf", "Kings Peak.pdf"].map(Shelf.file)),
        ], missing: missing)
    }

    private func start(_ rooms: FakeRooms) async throws -> (GroupsModel, String) {
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        owner.folderPause = .milliseconds(1)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try #require(owner.group(room))))
        return (owner, room)
    }

    private func rows(_ model: GroupsModel, _ room: String) async throws -> [GroupDocRowItem] {
        await model.loadDocs(in: try #require(model.group(room)))
        guard case .ready(let rows) = model.docsLoadState[room] else { return [] }
        return rows
    }

    /// Starts it and waits until it stops, one way or another.
    private func add(_ folder: GroupFolder, _ model: GroupsModel, _ room: String) async throws {
        model.addFolder(folder, to: try #require(model.group(room)))
        for _ in 0..<2_000 where model.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.folderUploads[room]?.isRunning != true)
    }

    @Test func aWholeFolderIsAddedAndKeepsItsFolders() async throws {
        let rooms = FakeRooms(me: "mckay"), library = shelf()
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: library), owner, room)
        #expect(owner.folderUploads[room] == nil)

        let rows = try await rows(owner, room)
        #expect(rows.count == 5)
        let top = GroupDocFolder.contents(of: [], in: rows)
        #expect(top.docs.isEmpty)
        #expect(top.folders == [GroupDocFolder(path: ["Uintas trip"], count: 5)])
        let inside = GroupDocFolder.contents(of: ["Uintas trip"], in: rows)
        #expect(inside.docs.map(\.title) == ["Gear list.pdf", "Permit.pdf", "Meals.pdf"])
        #expect(inside.folders == [GroupDocFolder(path: ["Uintas trip", "Maps"], count: 2)])
        #expect(GroupDocFolder.contents(of: ["Uintas trip", "Maps"], in: rows).docs.map(\.title) == ["Highline.pdf", "Kings Peak.pdf"])

        // No plain copy stays, and the group's own room, which everyone in it reads, never has a name in it.
        for copy in await library.copies { #expect(!FileManager.default.fileExists(atPath: copy.path)) }
        for case .post(_, _, _, let body) in rooms.rooms[room]?.timeline ?? [] {
            #expect(!body.contains("Uintas") && !body.contains("Maps") && !body.contains("Permit"))
        }
    }

    @Test func aFileThatCantBeReadDoesntHoldUpTheRest() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf(missing: ["Permit.pdf"])), owner, room)
        #expect(owner.folderUploads[room]?.unread == ["Permit.pdf"])
        #expect(owner.folderUploads[room]?.done == 4)
        #expect(try await rows(owner, room).count == 4)
        owner.stopFolder(in: try #require(owner.group(room)))
        #expect(owner.folderUploads[room] == nil)
    }

    @Test func offlineItWaitsAndCarriesOnByItself() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let sent = Counter()
        rooms.uploadBlobHandler = { _, _ in
            let number = await sent.next()
            guard number <= 2 else { throw SharedRoomError.unavailable("Offline") }
            return "mxc://totality/\(number)"
        }
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room]?.isWaiting != true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room]?.isWaiting == true)
        #expect(owner.folderUploads[room]?.isRunning == true)
        #expect(owner.folderUploads[room]?.problem == nil)
        #expect(owner.folderUploads[room]?.done == 2)

        rooms.uploadBlobHandler = nil
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room] == nil)
        #expect(try await rows(owner, room).map(\.title).sorted() == ["Gear list.pdf", "Highline.pdf", "Kings Peak.pdf", "Meals.pdf", "Permit.pdf"])
    }

    /// The first of 596 files stopped the rest on 2026-12-24.
    @Test func aFileTheServerRefusesDoesntHoldUpTheRest() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let sent = Counter()
        rooms.uploadBlobHandler = { _, _ in
            let number = await sent.next()
            guard number > 3 else { throw SharedRoomError.failed("Couldn’t upload file.") }
            return "mxc://totality/\(number)"
        }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room]?.done == 4)
        #expect(owner.folderUploads[room]?.left.map(\.name) == ["Gear list.pdf"])
        #expect(owner.folderUploads[room]?.problem == "Couldn’t upload file.")

        owner.retryFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func whenNothingGetsThroughItStopsAndKeepsEveryFile() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        rooms.uploadBlobHandler = { _, _ in throw SharedRoomError.failed("Couldn’t upload file.") }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room]?.done == 0)
        #expect(owner.folderUploads[room]?.left.count == 5)
        #expect(owner.folderUploads[room]?.refused.isEmpty == true)
    }

    @Test func leavingTotalityPausesItAndComingBackCarriesOn() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        await owner.leave(within: .seconds(10))
        #expect(!owner.isWorking)
        let done = owner.folderUploads[room]?.done
        try await Task.sleep(for: .milliseconds(400))
        #expect(owner.folderUploads[room]?.done == done)
        #expect(owner.folderUploads[room]?.isRunning == true)
        owner.cameBack()
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await rows(owner, room).count == 5)
    }

    /// Leaving Totality closes the message store, which can stop a file that has its row but isn't in it yet.
    @Test func aFileStoppedPartwayIsFinishedWithoutBeingAsked() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        var posts = 0
        rooms.failDocPost = { _ in
            posts += 1
            return posts == 1
        }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room] == nil)
        #expect(owner.pendingIncompleteDocs.isEmpty)
        #expect(owner.notice == nil)
        let rows = try await rows(owner, room)
        #expect(rows.count == 5)
        #expect(rows.allSatisfy { $0.problem == nil && $0.preview.title.hasSuffix(".pdf") })
    }

    /// Leaves with the message store shut, and comes back a little later.
    private func leaveBriefly(_ owner: GroupsModel, _ rooms: FakeRooms) async {
        rooms.isShut = true
        await owner.leave(within: .zero)
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            rooms.isShut = false
            owner.cameBack()
        }
    }

    @Test func whatWasShownStaysWhileTotalityIsAway() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let before = try await rows(owner, room)
        rooms.isShut = true
        await owner.leave(within: .zero)
        owner.notice = SharedRoomError.stillOpening.message
        await owner.loadDocs(in: try #require(owner.group(room)))
        #expect(owner.docsLoadState[room] == .ready(before))
        rooms.isShut = false
        owner.cameBack()
        #expect(owner.notice == nil && owner.docsToReadAgain.isEmpty)
    }

    /// Its pieces are on the server by then, so they aren't sent again and there's no second row.
    @Test func beingLeftBeforeTheRowIsMadeDoesntSendTheFileAgain() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let uploads = Counter()
        rooms.uploadBlobHandler = { [self] _, _ in
            if await uploads.next() == 1 { await leaveBriefly(owner, rooms) }
            return "mxc://usetotality.com/\(UUID().uuidString.lowercased())"
        }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room] == nil)
        #expect(await uploads.next() == 6)
        #expect(try await rows(owner, room).count == 5)
        #expect(owner.group(room)?.docs.count == 5)
    }

    @Test func beingLeftAsTheRowIsMadeNeverMakesASecond() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let uploads = Counter()
        rooms.uploadBlobHandler = { _, _ in
            _ = await uploads.next()
            return "mxc://usetotality.com/\(UUID().uuidString.lowercased())"
        }
        rooms.loseReceipt = [.doc]
        rooms.beforeDocClaimPost = { [self] _, _ in
            rooms.beforeDocClaimPost = nil
            await leaveBriefly(owner, rooms)
        }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room] == nil)
        #expect(await uploads.next() == 6)
        #expect(owner.notice == nil)
        let rows = try await rows(owner, room)
        #expect(rows.count == 5 && rows.allSatisfy { $0.problem == nil && !$0.canRetryIncomplete })
        #expect(owner.group(room)?.docs.count == 5)
    }

    /// The chat server refuses anything over about 24 MB.
    @Test func aBigFileGoesUpInPiecesAndComesBackWhole() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        let opened = place.appendingPathExtension("opened")
        let bytes = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: place)
        defer { for url in [place, opened] { try? FileManager.default.removeItem(at: url) } }
        let draft = try GroupDocAttachmentCrypto.sealFile(place, filename: "Atlas.pdf")
        defer { draft.cleanup() }
        let rooms = FakeRooms(me: "mckay")
        let locations = try await GroupDocAttachmentCrypto.send(draft.sealedFile, partSize: 100_000, progress: { _ in }) {
            try await rooms.uploadEncryptedBlob($0, progress: $1)
        }
        #expect(locations.count == 4)
        #expect(rooms.uploadedBlobs.values.allSatisfy { $0.count <= 100_000 })
        let attachment = try #require(GroupDocAttachmentCrypto.parseBlock(
            try GroupDocAttachmentCrypto.blockText(for: draft.attachment(locations: locations))
        ))
        let sealed = try await GroupDocAttachmentCrypto.fetch(attachment) { try await rooms.downloadEncryptedBlob(from: $0) }
        defer { try? FileManager.default.removeItem(at: sealed) }
        try GroupDocAttachmentCrypto.open(sealed, attachment: attachment, to: opened)
        #expect(try Data(contentsOf: opened) == bytes)

        // Pieces in another order never open.
        let mixed = draft.attachment(locations: locations.reversed())
        let wrong = try await GroupDocAttachmentCrypto.fetch(mixed) { try await rooms.downloadEncryptedBlob(from: $0) }
        defer { try? FileManager.default.removeItem(at: wrong) }
        #expect(throws: (any Error).self) { try GroupDocAttachmentCrypto.open(wrong, attachment: mixed, to: opened) }
    }

    @Test func addingItAgainLeavesOutWhatIsThere() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf(missing: ["Permit.pdf"])), owner, room)
        owner.stopFolder(in: try #require(owner.group(room)))
        _ = try await rows(owner, room)
        let again = owner.withoutKnown(try await GroupFolder.reading(trip, from: shelf()), in: try #require(owner.group(room)))
        #expect(again.files.map(\.name) == ["Permit.pdf"])
        #expect(again.known == 4)
    }

    @Test func nothingElseIsAddedWhileAFolderIs() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let group = try #require(owner.group(room))
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: group)
        #expect(await owner.addFromReader(Shelf.file("Atlas.pdf"), source: shelf(), in: group) == nil)
        #expect(owner.notice?.contains("Uintas trip") == true)
        owner.stopFolder(in: group)
        #expect(owner.folderUploads[room] == nil)
    }

    @Test func anEmptyFolderSaysSo() async throws {
        let empty = ReaderPlace(id: UUID(), title: "Empty")
        await #expect(throws: GroupFolder.Problem.empty) { _ = try await GroupFolder.reading(empty, from: Shelf([empty.id: ReaderPage()])) }
    }

    /// Any number of files and folders (owner, 2026-12-24: "I don't want a limit").
    @Test func aBigFolderIsReadAndAddedWhole() async throws {
        let big = ReaderPlace(id: UUID(), title: "Everything")
        let inside = (0..<300).map { ReaderPlace(id: UUID(), title: "Folder \($0)") }
        var pages = Dictionary(uniqueKeysWithValues: inside.map { ($0.id, ReaderPage(files: (0..<10).map { Shelf.file("\($0).pdf") })) })
        pages[big.id] = ReaderPage(folders: inside)
        #expect(try await GroupFolder.reading(big, from: Shelf(pages)).files.count == 3_000)

        let many = ReaderPlace(id: UUID(), title: "Scans")
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let library = Shelf([many.id: ReaderPage(files: (1...120).map { Shelf.file("Scan \($0).pdf") })])
        owner.addFolder(try await GroupFolder.reading(many, from: library), to: try #require(owner.group(room)))
        for _ in 0..<12_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(owner.folderUploads[room] == nil)
        guard case .ready(let listed) = owner.docsLoadState[room] else { Issue.record("Nothing's listed"); return }
        #expect(listed.map(\.title) == (1...120).map { "Scan \($0).pdf" })
        #expect(try await rows(owner, room) == listed)
        #expect(owner.docsArriving.isEmpty)
    }

    /// A doc someone else adds shows without reading the others again, and one that's gone doesn't come back.
    @Test func onlyWhatChangedIsReadAgain() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let before = try await rows(owner, room)
        #expect(before.count == 5)
        rooms.historyReads = []
        await owner.loadChangedDocs(in: try #require(owner.group(room)))
        #expect(rooms.historyReads.isEmpty)

        owner.posted(in: before[1].doc.room)
        await owner.loadChangedDocs(in: try #require(owner.group(room)))
        #expect(Set(rooms.historyReads).isDisjoint(with: Set(before.map(\.doc.room)).subtracting([before[1].doc.room])))
        #expect(rooms.historyReads.contains(before[1].doc.room))
        #expect(owner.docsLoadState[room] == .ready(before))

        // Someone posts in one that has been read while the rest are still being read.
        rooms.beforeFreshMembers = nil
        owner.docsLoadState[room] = nil
        let loading = Task { await owner.loadDocs(in: try #require(owner.group(room))) }
        await Task.yield()
        owner.posted(in: before[0].doc.room)
        try await loading.value
        #expect(owner.docsLoadState[room] == .ready(before))
        #expect(owner.docChangesRead[before[0].doc.room] == owner.docChanges[before[0].doc.room])

        // Taken away while the whole list is being read.
        rooms.rooms[before[2].doc.room]?.joined.remove("mckay")
        await owner.loadDocs(in: try #require(owner.group(room)))
        #expect(owner.docsLoadState[room] == .ready(before.filter { $0.id != before[2].id }))
    }

    /// A file that's in two of the folders is one document.
    @Test func aFileInTwoFoldersIsAddedOnce() async throws {
        let file = Shelf.file("Permit.pdf")
        let library = Shelf([trip.id: ReaderPage(folders: [maps], files: [file]), maps.id: ReaderPage(files: [file])])
        #expect(try await GroupFolder.reading(trip, from: library).files.count == 1)
    }

    /// From the Files app: hidden files and links to somewhere else are never read.
    @Test func aFolderFromThisPhoneIsReadWithItsFolders() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Studio"), inner = folder.appendingPathComponent("Glazes")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("kiln".utf8).write(to: folder.appendingPathComponent("Kiln.txt"))
        try Data("ash".utf8).write(to: inner.appendingPathComponent("Ash.txt"))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".hidden"))
        try Data("private".utf8).write(to: home.appendingPathComponent("Private.txt"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Link.txt"), withDestinationURL: home.appendingPathComponent("Private.txt"))
        let read = try await GroupFolder.reading(folder)
        #expect(read.name == "Studio")
        #expect(read.files.map(\.name) == ["Kiln.txt", "Ash.txt"])
        #expect(read.files.map(\.folder) == [["Studio"], ["Studio", "Glazes"]])
        let copy = try await read.files[1].copy()
        #expect(try Data(contentsOf: copy) == Data("ash".utf8))
        // Swapped for a link after it was listed.
        try FileManager.default.removeItem(at: inner)
        let elsewhere = home.appendingPathComponent("Elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: elsewhere.appendingPathComponent("Ash.txt"))
        try FileManager.default.createSymbolicLink(at: inner, withDestinationURL: elsewhere)
        await #expect(throws: ReaderAttachmentError.changed) { _ = try await read.files[1].copy() }
        ReaderCopies.remove(copy)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// Anyone who can add a file could have written anything as its folder.
    @Test func foldersFromOthersAreTidiedBeforeTheyreShown() {
        #expect(GroupDocAttachment.shownFolder(nil).isEmpty)
        #expect(GroupDocAttachment.shownFolder([" Maps ", "", "\n"]) == ["Maps"])
        #expect(GroupDocAttachment.shownFolder(Array(repeating: "a", count: 40)).count == 8)
        #expect(GroupDocAttachment.shownFolder([String(repeating: "a", count: 500)]).first?.count == 100)
    }
}
