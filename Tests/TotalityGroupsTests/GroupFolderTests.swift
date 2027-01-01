import Foundation
import Testing
@testable import TotalityReader
import TotalityCore
@testable import TotalityGroups

/// A library with folders in it, as the Reader and Google Drive give them.
private actor Shelf: ReaderAttachmentSource {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.file]
    var pages: [UUID: ReaderPage]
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
        // An edited one, whose size differs, has other words in it.
        let edited = item.byteCount == item.filename.utf8.count ? "" : " \(item.byteCount)"
        try Data((item.filename + edited).utf8).write(to: place)
        copies.append(place)
        return place
    }

    func set(_ files: [ReaderAttachment], in folder: ReaderPlace, folders: [ReaderPlace]) {
        pages[folder.id] = ReaderPage(folders: folders, files: files)
    }

    static func file(_ name: String) -> ReaderAttachment {
        let id = UUID()
        return ReaderAttachment(
            ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: name)),
            filename: name, mimeType: "application/pdf", detail: "PDF", byteCount: name.utf8.count
        )
    }
}

private actor Origins: GroupOriginKeeping {
    private(set) var kept: [String: GroupOrigin] = [:]
    func groupOrigin(_ doc: String) -> GroupOrigin? { kept[doc] }
    func keepGroupOrigin(_ origin: GroupOrigin) { kept[origin.doc] = kept[origin.doc].map { GroupOrigin.merged($0, origin) } ?? origin }
}

private actor Counter {
    private var count = 0
    private(set) var now = 0
    private(set) var most = 0
    func next() -> Int { count += 1; return count }
    func enter() { now += 1; most = max(most, now) }
    func leave() { now -= 1 }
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

    fileprivate func rows(_ model: GroupsModel, _ room: String) async throws -> [GroupDocRowItem] {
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

    @Test func theProgressBoxShowsThePagesNumbersAndNothingGoesTwice() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        owner.jobs = jobs
        let sent = Counter()
        rooms.uploadBlobHandler = { _, _ in
            let number = await sent.next()
            guard number <= 2 else { throw SharedRoomError.unavailable("Offline") }
            return "mxc://totality/\(number)"
        }
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        for _ in 0..<2_000 where jobs.jobs.first?.state != .waiting || owner.folderUploads[room]?.done != 2 { try await Task.sleep(for: .milliseconds(5)) }
        let job = try #require(jobs.jobs.first)
        #expect(job.state == .waiting)
        #expect(job.name == "Uintas trip")
        #expect(job.amount == .items(done: 2, total: 5))
        #expect(jobs.jobs.count == 1)

        let after = Counter()
        rooms.uploadBlobHandler = { _, _ in "mxc://totality/later\(await after.next())" }
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        // The two that were in aren't sent again.
        #expect(await after.next() == 4)
        #expect(jobs.job(job.id)?.state == .finished)
        #expect(jobs.job(job.id)?.amount == .items(done: 5, total: 5))
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func theBoxPausesCarriesOnAndCancels() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        owner.jobs = jobs
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        let job = try #require(jobs.jobs.first).id
        jobs.pause(job)
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(jobs.job(job)?.state == .paused)
        #expect(jobs.controls(of: job).resume != nil && jobs.controls(of: job).pause == nil)
        for _ in 0..<200 where jobs.job(job)?.isDue != true { try await Task.sleep(for: .milliseconds(5)) }
        jobs.cancel(job)
        #expect(jobs.job(job)?.state == .cancelled("Nothing was added."))
        #expect(owner.folderUploads[room] == nil)
    }

    @Test func signingOutLeavesNothingInTheBox() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let jobs = ProgressJobs(showsAfter: .zero)
        owner.jobs = jobs
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        jobs.clear()
        owner.signedOut(account: UUID())
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(jobs.jobs.isEmpty)
    }

    /// GRP-32: one file's contents are replaced where it stands, and the old one can be put back.
    @Test func replacingAFileKeepsItsPlaceAndTheOldOneCanComeBack() async throws {
        let rooms = FakeRooms(me: "mckay"), library = shelf()
        let (owner, room) = try await start(rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        try await add(try await GroupFolder.reading(trip, from: library), owner, room)
        let listed = try await rows(owner, room)
        let row = try #require(listed.first { $0.title == "Permit.pdf" })
        let place = try #require(row.file), group = try #require(owner.group(room))
        let old = try #require(await owner.currentFile(place, in: row.doc, group: group)).attachment
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("Permit-\(UUID().uuidString).pdf")
        try Data("newer words".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        guard case .replaced(let new) = await owner.replaceFile(place, in: row.doc, with: source, expected: old.id, group: group)
        else { Issue.record("not replaced"); return }
        #expect(new.keyData != old.keyData && new.location != old.location)
        #expect(new.filename == old.filename && new.folder == old.folder && new.lineage == old.id)
        let after = try await rows(owner, room)
        #expect(after.map(\.id) == listed.map(\.id))

        // A second change made from what was seen before it is stopped, and nothing moves.
        let stale = await owner.replaceFile(place, in: row.doc, with: source, expected: old.id, group: group)
        #expect(stale == .newer(by: "mckay"))
        #expect(await owner.currentFile(place, in: row.doc, group: group)?.attachment.id == new.id)

        let versions = await owner.fileVersions(place, in: row.doc, group: group)
        #expect(versions.map(\.attachment.id) == [old.id, new.id])
        _ = await owner.restore(try #require(versions.first), at: place, in: row.doc, expected: new.id, group: group)
        #expect(await owner.currentFile(place, in: row.doc, group: group)?.attachment.keyData == old.keyData)
        let again = await owner.fileVersions(place, in: row.doc, group: group)
        // Old, new, old: three rows, each its own.
        #expect(again.count == 3 && Set(again.map(\.id)).count == 3)
        // The group's room never hears of the file.
        for case .post(_, _, _, let body) in rooms.rooms[room]?.timeline ?? [] { #expect(!body.contains("Permit")) }
    }

    /// What's added is remembered, and an update sends only what changed or is new. What's gone stays.
    @Test func updatingAFolderSendsOnlyWhatChangedOrIsNew() async throws {
        let rooms = FakeRooms(me: "mckay"), library = shelf(), origins = Origins()
        let (owner, room) = try await start(rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        owner.readerAttachments = library
        owner.origins = origins
        try await add(try await GroupFolder.reading(trip, from: library), owner, room)
        let listed = try await rows(owner, room)
        let docRoom = try #require(listed.first).doc.room
        let group = try #require(owner.group(room))
        #expect(await origins.kept[docRoom]?.files.count == 5)
        #expect(await owner.originalChanges(docRoom, in: group)?.isUpToDate == true)

        let files = try #require(await library.pages[trip.id]).files
        let permit = files[1]
        let edited = ReaderAttachment(ref: permit.ref, filename: permit.filename, mimeType: permit.mimeType, detail: permit.detail, byteCount: 99)
        await library.set([files[0], edited, Shelf.file("Snow report.pdf")], in: trip, folders: [maps])
        let plan = try #require(await owner.originalChanges(docRoom, in: group))
        #expect(plan.changed.map(\.name) == ["Permit.pdf"] && plan.changed.first?.newerBy == nil)
        #expect(plan.new.map(\.item.filename) == ["Snow report.pdf"])
        #expect(plan.gone.map(\.name) == ["Meals.pdf"])

        let copies = await library.copies.count
        #expect(await owner.startUpdate(plan, titled: "Uintas trip", in: group) == nil)
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room] == nil)
        #expect(await library.copies.count == copies + 2)
        let after = try await rows(owner, room)
        #expect(after.count == 6 && Set(listed.map(\.id)).isSubset(of: Set(after.map(\.id))))
        let place = try #require(plan.changed.first?.place), doc = try #require(after.first).doc
        #expect(await owner.fileVersions(place, in: doc, group: group).count == 2)
        let left = try #require(await owner.originalChanges(docRoom, in: group))
        #expect(left.changed.isEmpty && left.new.isEmpty && left.gone.count == 1)
        for case .post(_, _, _, let body) in rooms.rooms[room]?.timeline ?? [] { #expect(!body.contains("Snow") && !body.contains("Uintas")) }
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
        for _ in 0..<2_000 where owner.folderUploads[room]?.isWaiting != true || owner.folderUploads[room]?.done != 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room]?.isWaiting == true)
        #expect(owner.folderUploads[room]?.isRunning == true)
        #expect(owner.folderUploads[room]?.problem == nil)
        #expect(owner.folderUploads[room]?.done == 2)

        rooms.uploadBlobHandler = nil
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room] == nil)
        #expect(try await rows(owner, room).map(\.title).sorted() == ["Gear list.pdf", "Highline.pdf", "Kings Peak.pdf", "Meals.pdf", "Permit.pdf"])
    }

    @Test func pausedItStartsNothingNewAndResumeFinishes() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        owner.pauseFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room]?.isPaused == true)
        #expect(owner.folderUploads[room]?.done == 0)
        owner.retryFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await rows(owner, room).count == 5)
    }

    /// The first of 596 files stopped the rest on 2026-12-24.
    @Test func aFileTheServerRefusesDoesntHoldUpTheRest() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        // Told apart by its size, since that's all the server can see of it.
        let plain = try ReaderCopies.place(named: "Gear list.pdf")
        try Data("Gear list.pdf".utf8).write(to: plain)
        let draft = try GroupDocAttachmentCrypto.sealFile(plain, filename: "Gear list.pdf")
        let size = try Data(contentsOf: draft.sealedFile).count
        draft.cleanup()
        ReaderCopies.remove(plain)
        rooms.uploadBlobHandler = { file, _ in
            guard try Data(contentsOf: file).count != size else { throw SharedRoomError.failed("Couldn’t upload file.") }
            return "mxc://totality/\(UUID().uuidString.lowercased())"
        }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room]?.done == 4)
        #expect(owner.folderUploads[room]?.left.map(\.name) == ["Gear list.pdf"])
        #expect(owner.folderUploads[room]?.problem == "Couldn’t upload file.")

        rooms.uploadBlobHandler = nil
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

    /// 8 files took 20 minutes on 2026-12-25, when each had a room of its own.
    @Test func aFolderIsOneDocAndSeveralFilesGoUpAtOnce() async throws {
        let many = ReaderPlace(id: UUID(), title: "Scans")
        let library = Shelf([many.id: ReaderPage(files: (1...40).map { Shelf.file("Scan \($0).pdf") })])
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let going = Counter()
        rooms.uploadBlobHandler = { _, _ in
            await going.enter()
            try await Task.sleep(for: .milliseconds(10))
            await going.leave()
            return "mxc://usetotality.com/\(UUID().uuidString.lowercased())"
        }
        try await add(try await GroupFolder.reading(many, from: library), owner, room)
        #expect(owner.folderUploads[room] == nil)
        #expect(await going.most == 4)
        #expect(owner.group(room)?.docs.count == 1)
        let rows = try await rows(owner, room)
        #expect(rows.map(\.title) == (1...40).map { "Scan \($0).pdf" })
        #expect(Set(rows.map(\.id)).count == 40)
        #expect(rows.allSatisfy { $0.docTitle == "Scans" && $0.preview.folder == ["Scans"] })
        // Ask is offered the folder once.
        #expect(await owner.askSourceOptions(in: try #require(owner.group(room))).count { if case .doc = $0.kind { true } else { false } } == 1)
    }

    @Test func moreOfAFolderGoesInTheSameDocAfterTheRest() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf(missing: ["Permit.pdf"])), owner, room)
        owner.stopFolder(in: try #require(owner.group(room)))
        let again = owner.withoutKnown(try await GroupFolder.reading(trip, from: shelf()), in: try #require(owner.group(room)))
        try await add(again, owner, room)
        #expect(owner.group(room)?.docs.count == 1)
        #expect(try await rows(owner, room).map(\.title) == ["Gear list.pdf", "Meals.pdf", "Highline.pdf", "Kings Peak.pdf", "Permit.pdf"])
    }

    /// An answer that never came may have been a yes, so it's sent again, and that never makes a second row.
    @Test func filesSentTwiceAreThereOnce() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let row = try #require(try await rows(owner, room).first), host = StubGroupDocHost(docKind: .reader)
        let opened = try await owner.openDocState(row.doc, in: try #require(owner.group(room)))
        let files = try #require(host.files(room: row.doc.room, replay: opened.state.replay))
        for post in try host.payloads(adding: files.map(\.attachment), places: files.indices.map(Double.init), to: try #require(row.doc.docID)) {
            try await owner.postDocMutation(post, in: row.doc, group: try #require(owner.group(room)))
        }
        #expect(try await rows(owner, room).count == 5)
    }

    /// Cut off partway, the message store can take minutes to get over it.
    @Test func leavingWaitsForWhatIsOnItsWay() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let going = Counter()
        rooms.uploadBlobHandler = { _, _ in
            await going.enter()
            try await Task.sleep(for: .milliseconds(200))
            await going.leave()
            return "mxc://usetotality.com/\(UUID().uuidString.lowercased())"
        }
        owner.addFolder(try await GroupFolder.reading(trip, from: shelf()), to: try #require(owner.group(room)))
        for _ in 0..<2_000 where await going.now == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await owner.leave(within: .seconds(10))
        #expect(await going.now == 0)
        #expect(owner.folderSteps == 0 && owner.toppingUpPoolRooms.isEmpty)
        owner.cameBack()
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func aLinkCanNameOneFileOfAFolder() throws {
        let file = UUID()
        let link = try #require(GroupDocLink(group: "!g:usetotality.com", doc: "!d:usetotality.com", file: file))
        #expect(GroupDocLink(link.url) == link)
        #expect(link.url.absoluteString.contains(file.uuidString.lowercased()))
        #expect(GroupDocLink(URL(string: "totality://groupdoc?group=!g:x&doc=!d:x&file=nope")!) == nil)
        #expect(GroupDocLink(URL(string: "totality://groupdoc?group=!g:x&doc=!d:x&title=Permit")!) == nil)
    }

    // MARK: Taking docs out

    private func shown(_ model: GroupsModel, _ room: String) throws -> [GroupDocRowItem] {
        guard case .ready(let rows) = model.docsLoadState[room] else { return [] }
        return model.shownRows(rows, in: try #require(model.group(room)))
    }

    private func finishRemoving(_ model: GroupsModel, _ room: String) async throws {
        for _ in 0..<2_000 where model.docRemovals[room]?.contains(where: { $0.problem == nil }) == true { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func oneFileGoesAndTheRestStay() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        owner.docRemovalWait = 0.05
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let permit = try #require(try await rows(owner, room).first { $0.title == "Permit.pdf" })
        #expect(owner.removeDocs([permit], titled: "Permit.pdf", canUndo: true, in: try #require(owner.group(room))) == nil)
        // Gone from the list right away.
        #expect(try shown(owner, room).count == 4)
        try await finishRemoving(owner, room)
        #expect(owner.docRemovals[room] == nil)
        #expect(try await rows(owner, room).map(\.title) == ["Gear list.pdf", "Meals.pdf", "Highline.pdf", "Kings Peak.pdf"])
        #expect(await owner.remover(of: permit.doc, file: permit.file, in: try #require(owner.group(room))) == "mckay")
        // It can be added again.
        let again = owner.withoutKnown(try await GroupFolder.reading(trip, from: shelf()), in: try #require(owner.group(room)))
        #expect(again.files.map(\.name) == ["Permit.pdf"])
        try await add(again, owner, room)
        #expect(try await rows(owner, room).count == 5)
        #expect(owner.group(room)?.docs.count == 1)
    }

    @Test func undoPutsItBackAndNothingIsSent() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let group = try #require(owner.group(room)), all = try await rows(owner, room)
        let posts = rooms.rooms[all[0].doc.room]?.timeline.count
        owner.removeDocs([all[0]], titled: all[0].title, canUndo: true, in: group)
        #expect(try shown(owner, room).count == 4)
        owner.undoRemoval(try #require(owner.docRemovals[room]?.first?.id), in: group)
        #expect(try shown(owner, room) == all)
        try await Task.sleep(for: .milliseconds(300))
        #expect(rooms.rooms[all[0].doc.room]?.timeline.count == posts)
    }

    @Test func aWholeFolderGoesAtOnceAndItsNameCanBeUsedAgain() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let all = try await rows(owner, room)
        owner.removeDocs(all, titled: "Uintas trip", canUndo: false, in: try #require(owner.group(room)))
        try await finishRemoving(owner, room)
        #expect(try await rows(owner, room).isEmpty)
        #expect(await owner.remover(of: all[0].doc, file: all[0].file, in: try #require(owner.group(room))) == "mckay")
        // The same folder starts over in a doc of its own.
        _ = await owner.topUpDocPool(in: try #require(owner.group(room)))
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func whatSomeoneAddsAsTheLastFileGoesIsKept() async throws {
        let rooms = FakeRooms(me: "mckay"), host = StubGroupDocHost(docKind: .reader)
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(maps, from: shelf()), owner, room)
        let all = try await rows(owner, room), group = try #require(owner.group(room)), doc = all[0].doc
        // Not in what this phone shows yet.
        let file = GroupDocAttachment(
            id: UUID(), filename: "Late.pdf", byteCount: 1, location: "mxc://usetotality.com/late", keyData: Data(repeating: 1, count: 32),
            chunked: true, folder: ["Maps"], inFolderDoc: true
        )
        for post in try host.payloads(adding: [file], places: [9], to: try #require(doc.docID)) { try await owner.postDocMutation(post, in: doc, group: group) }
        owner.removeDocs(all, titled: "Maps", canUndo: false, in: group)
        try await finishRemoving(owner, room)
        #expect(try await rows(owner, room).map(\.title) == ["Late.pdf"])
    }

    /// The doc counts as there with its first post, which has only some of the files.
    @Test func filesLeftOutOfAHalfMadeDocAreSentAgain() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        rooms.failDocPost = { _ in true }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room]?.problem != nil)
        var failed = false
        rooms.failDocPost = { body in
            guard !failed, body.contains("\"kind\":\"blocks\"") else { return false }
            failed = true
            return true
        }
        owner.retryFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room] == nil)
        #expect(try await rows(owner, room).count == 5)
        #expect(owner.group(room)?.docs.count == 1)
    }

    /// The connection goes just as the group takes the folder, and stays away until every try is used up.
    @Test func tryAgainAfterALostAnswerDoesntMakeASecondFolder() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        rooms.loseReceipt = [.doc]
        rooms.beforeDocClaimPost = { [weak rooms] _, _ in rooms?.offline = true }
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room]?.problem != nil)
        rooms.beforeDocClaimPost = nil
        rooms.offline = false
        owner.retryFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.folderUploads[room] == nil)
        await owner.load()
        #expect(owner.group(room)?.docs.count == 1)
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func aFolderWhoseDocWasClosedStartsOver() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let doc = try #require(try await rows(owner, room).first?.doc)
        try await owner.postDocMutation(GroupsModel.closeBody, in: doc, group: try #require(owner.group(room)))
        _ = await owner.topUpDocPool(in: try #require(owner.group(room)))
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        #expect(owner.folderUploads[room] == nil)
        #expect(try await rows(owner, room).count == 5)
    }

    @Test func onlyAdminsCanRemove() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let row = try #require(try await rows(owner, room).first)
        let editor = GroupDocRowItem(doc: row.doc, preview: row.preview, accessLevel: 50, file: row.file, folderName: row.folderName)
        #expect(!GroupsModel.canRemove(editor))
        #expect(owner.removeDocs([editor], titled: "x", canUndo: false, in: try #require(owner.group(room))) != nil)
        #expect(owner.docRemovals[room] == nil)
    }

    @Test func oneThatDoesntWorkComesBackAndCanBeTriedAgain() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let all = try await rows(owner, room), group = try #require(owner.group(room))
        rooms.failDocPost = { _ in true }
        owner.removeDocs(all, titled: "Uintas trip", canUndo: false, in: group)
        try await finishRemoving(owner, room)
        #expect(owner.docRemovals[room]?.first?.problem != nil)
        #expect(try shown(owner, room).count == 5)
        rooms.failDocPost = nil
        owner.retryRemoval(try #require(owner.docRemovals[room]?.first?.id), in: group)
        try await finishRemoving(owner, room)
        #expect(owner.docRemovals[room] == nil)
        #expect(try await rows(owner, room).isEmpty)
    }

    @Test func leavingTotalityDoesntForgetOneThatCouldBeUndone() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        try await add(try await GroupFolder.reading(trip, from: shelf()), owner, room)
        let all = try await rows(owner, room)
        owner.removeDocs([all[0]], titled: all[0].title, canUndo: true, in: try #require(owner.group(room)))
        await owner.leave(within: .seconds(10))
        owner.cameBack()
        try await finishRemoving(owner, room)
        #expect(try await rows(owner, room).count == 4)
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
        #expect(owner.group(room)?.docs.count == 1)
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
        #expect(owner.group(room)?.docs.count == 1)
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
        for name in ["Gear list.pdf", "Permit.pdf", "Meals.pdf", "Highline.pdf", "Kings Peak.pdf"] {
            _ = await owner.topUpDocPool(in: try #require(owner.group(room)))
            #expect(await owner.addFromReader(Shelf.file(name), source: shelf(), in: try #require(owner.group(room))) != nil)
        }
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

extension GroupFolderTests {
    @Test func sealedCheckpointAt312RestoresOnlyTheRemaining284AndCancelSurvivesRelaunch() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (owner, room) = try await start(rooms)
        let group = try #require(owner.group(room))
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        let store = SavedSnapshotStore.encrypted(rootKey: key, account: "owner", baseDirectory: directory)
        let source = Shelf([trip.id: ReaderPage(files: (1...596).map { Shelf.file("Private scan \($0).pdf") })])
        let folder = try await GroupFolder.reading(trip, from: source)
        var upload = GroupFolderUpload(id: folder.id, name: folder.name, total: 596, left: Array(folder.files.dropFirst(312)))
        upload.isPaused = true
        owner.snapshotStore = store
        owner.folderUploads[room] = upload
        #expect(await owner.checkpoint(upload.id, group))
        let account = SavedSnapshotStore.accountDirectory(for: "owner", in: directory)
        for url in try FileManager.default.contentsOfDirectory(at: account, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: url).range(of: Data("Private scan".utf8)) == nil)
            #expect(!url.lastPathComponent.contains("Private"))
        }
        let next = GroupsModel(rooms: rooms)
        next.docHosts = owner.docHosts
        next.readerAttachments = source
        await next.load()
        next.snapshotStore = .encrypted(rootKey: key, account: "owner", baseDirectory: directory)
        await next.restoreFolder(in: group)
        let restored = try #require(next.folderUploads[room])
        #expect(restored.done == 312 && restored.total == 596 && restored.isPaused)
        #expect(restored.left.map(\.id) == upload.left.map(\.id))
        #expect(restored.left.first?.name == "Private scan 313.pdf")
        #expect(await source.copies.isEmpty)
        next.stopFolder(in: group)
        for _ in 0..<100 where await store.load(FolderCheckpoint.self, key: "groups.folder." + room) != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        await next.restoreFolder(in: group)
        #expect(next.folderUploads[room] == nil)
    }

    @Test func refusedFileIsRetriedAloneAfterReopening() async throws {
        let source = shelf()
        let folder = try await GroupFolder.reading(trip, from: source)
        var upload = GroupFolderUpload(id: folder.id, name: folder.name, total: folder.files.count, left: [])
        upload.refused = [folder.files[1]]
        upload.problem = "Try again"
        let data = try JSONEncoder().encode(FolderCheckpoint(upload))
        let resumed = try JSONDecoder().decode(FolderCheckpoint.self, from: data).restore(source: source)
        #expect(resumed.left.map(\.name) == ["Permit.pdf"])
        #expect(resumed.done == 4)
        let copy = try await resumed.left[0].copy()
        defer { ReaderCopies.remove(copy) }
        #expect(await source.copies.count == 1)
    }
}

extension GroupFolderTests {
    @Test func retryAfterRelaunchReadsOnlyTheFailedSource() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (first, room) = try await start(rooms)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        first.snapshotStore = .encrypted(rootKey: key, account: "owner", baseDirectory: directory)
        let source = shelf(missing: ["Permit.pdf"])
        first.readerAttachments = source
        try await add(try await GroupFolder.reading(trip, from: source), first, room)
        await first.folderTasks[room]?.value
        #expect(first.folderUploads[room]?.done == 4)
        let restarted = GroupsModel(rooms: rooms)
        restarted.docHosts = first.docHosts
        let restoredSource = shelf()
        restarted.readerAttachments = restoredSource
        await restarted.load()
        restarted.snapshotStore = .encrypted(rootKey: key, account: "owner", baseDirectory: directory)
        let group = try #require(restarted.group(room))
        await restarted.restoreFolder(in: group)
        await restarted.folderTasks[room]?.value
        #expect(restarted.folderUploads[room]?.unread == ["Permit.pdf"])
        restarted.retryFolder(in: group)
        await restarted.folderTasks[room]?.value
        #expect(restarted.folderUploads[room] == nil)
        #expect(await restoredSource.copies.map(\.lastPathComponent) == ["Permit.pdf"])
        let files = try await rows(restarted, room)
        #expect(files.count == 5)
        #expect(Set(files.map(\.id)).count == 5)
        #expect(Set(files.map { $0.doc.room }).count == 1)
    }

    @Test func duplicateNormalizedPathsAreReviewedOnce() async throws {
        let rooms = FakeRooms(me: "mckay")
        let (model, room) = try await start(rooms)
        let source = Shelf([trip.id: ReaderPage(files: ["Trail:map.pdf", "Trail-map.pdf"].map(Shelf.file))])
        let picked = try await GroupFolder.reading(trip, from: source)
        let reviewed = model.withoutKnown(picked, in: try #require(model.group(room)))
        #expect(reviewed.known == 1)
        #expect(reviewed.files.count == 1)
    }
}

extension GroupFolderTests {
    /// GRP-33: your own writing as a live group doc. A member opens it with its photo, sealed under a new key;
    /// someone outside can't; an impatient second tap makes one doc.
    @Test func writingGoesInWholeWithItsPhotoSealed() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try #require(owner.group(room))))
        let photo = GroupDocPhoto(id: UUID(), data: Data("a picture of the camp".utf8), isPNG: true)
        let writing = GroupDocText(
            title: "Trip plan", text: "Day one\n\n![Photo](totality-photo:\(photo.id.uuidString.lowercased()))\n\n| a | b |",
            photos: [photo])
        let group = try #require(owner.group(room))

        async let first = owner.createDoc(writing, in: group)
        async let second = owner.createDoc(writing, in: group)
        let made = await [first, second].compactMap { $0 }
        #expect(made.count == 1)

        let listed = try await rows(owner, room)
        #expect(listed.map(\.title) == ["Trip plan"])
        let doc = try #require(listed.first).doc
        let state = try await owner.openDocState(doc, in: group).state
        #expect(state.replay.isComplete)
        let shared = SharedDocState.build(room: doc.room, history: state.replay.sanitizedHistory)
        #expect(shared.isComplete && shared.text.contains("| a | b |") && shared.text.contains("totality-photo:"))
        let record = try #require(shared.photos[photo.id])
        #expect(!rooms.uploadedBlobs.values.contains { $0.range(of: photo.data) != nil })
        let opened = try await record.opened { try #require(rooms.uploadedBlobs[$0]) }
        #expect(opened.data == photo.data)

        // Half of it is never taken for the whole.
        let parts = try await ReaderGroupDocHost().initialPayloads(writing: writing) { _ in "mxc://test/1" }.payloads
        #expect(parts.count == 3)

        rooms.me = "zed"
        let outsider = GroupsModel(rooms: rooms)
        await #expect(throws: (any Error).self) { try await outsider.openDocState(doc, in: group) }
    }
}

extension GroupFolderTests {
    /// The trip folder added and remembered, with one file then edited on the shelf.
    private func edited(_ library: Shelf, _ origins: Origins, _ rooms: FakeRooms) async throws -> (GroupsModel, String, GroupRefresh) {
        let (owner, room) = try await start(rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        owner.readerAttachments = library
        owner.origins = origins
        try await add(try await GroupFolder.reading(trip, from: library), owner, room)
        let docRoom = try #require(try await rows(owner, room).first).doc.room
        let files = try #require(await library.pages[trip.id]).files
        let permit = files[1]
        let newer = ReaderAttachment(ref: permit.ref, filename: permit.filename, mimeType: permit.mimeType, detail: permit.detail, byteCount: 99)
        await library.set([files[0], newer], in: trip, folders: [maps])
        let group = try #require(owner.group(room))
        let plan = try #require(await owner.originalChanges(docRoom, in: group))
        #expect(plan.changed.map(\.name) == ["Permit.pdf"] && plan.gone.map(\.name) == ["Meals.pdf"])
        return (owner, room, plan)
    }

    private func settle(_ owner: GroupsModel, _ room: String) async throws {
        for _ in 0..<2_000 where owner.folderUploads[room]?.isRunning == true { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func anUpdatePausesAndResumes() async throws {
        let rooms = FakeRooms(me: "mckay"), origins = Origins()
        let (owner, room, plan) = try await edited(shelf(), origins, rooms)
        #expect(await owner.startUpdate(plan, titled: "Uintas trip", in: try #require(owner.group(room))) == nil)
        owner.pauseFolder(in: try #require(owner.group(room)))
        try await settle(owner, room)
        #expect(owner.folderUploads[room]?.isPaused == true && owner.folderUploads[room]?.done == 0)
        owner.retryFolder(in: try #require(owner.group(room)))
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await owner.originalChanges(plan.room, in: try #require(owner.group(room)))?.changed.isEmpty == true)
    }

    @Test func aCancelledUpdateChangesNothing() async throws {
        let rooms = FakeRooms(me: "mckay"), origins = Origins()
        let (owner, room, plan) = try await edited(shelf(), origins, rooms)
        #expect(await owner.startUpdate(plan, titled: "Uintas trip", in: try #require(owner.group(room))) == nil)
        owner.stopFolder(in: try #require(owner.group(room)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(owner.folderUploads[room] == nil)
        #expect(await owner.originalChanges(plan.room, in: try #require(owner.group(room)))?.changed.count == 1)
    }

    @Test func anUpdateGoesOnAfterTotalityWasLeft() async throws {
        let rooms = FakeRooms(me: "mckay"), origins = Origins()
        let (owner, room, plan) = try await edited(shelf(), origins, rooms)
        #expect(await owner.startUpdate(plan, titled: "Uintas trip", in: try #require(owner.group(room))) == nil)
        await owner.leave(within: .seconds(10))
        owner.cameBack()
        for _ in 0..<2_000 where owner.folderUploads[room] != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await owner.originalChanges(plan.room, in: try #require(owner.group(room)))?.changed.isEmpty == true)
    }

    @Test func aGoneFileIsTakenOutOnlyWhenChosenAndUndoPutsItBack() async throws {
        let rooms = FakeRooms(me: "mckay"), origins = Origins()
        let (owner, room, plan) = try await edited(shelf(), origins, rooms)
        let all = try await rows(owner, room)
        #expect(await owner.startUpdate(plan, titled: "Uintas trip", removingGone: true, in: try #require(owner.group(room))) == nil)
        let removal = try #require(owner.docRemovals[room]?.first)
        #expect(removal.left.map(\.title) == ["Meals.pdf"])
        owner.undoRemoval(removal.id, in: try #require(owner.group(room)))
        try await settle(owner, room)
        #expect(try await rows(owner, room).map(\.id) == all.map(\.id))
    }

    /// Drive is asked only for its modified time, here the revision.
    @Test func aDriveFileThatChangedIsFoundByItsRevision() async throws {
        let rooms = FakeRooms(me: "mckay"), origins = Origins()
        func drive(_ file: ReaderAttachment, _ revision: String) -> ReaderAttachment {
            ReaderAttachment(ref: file.ref, filename: file.filename, mimeType: file.mimeType, detail: file.detail,
                             byteCount: file.byteCount, revision: revision)
        }
        let plain = Shelf.file("Budget.pdf")
        let library = Shelf([trip.id: ReaderPage(files: [drive(plain, "monday")])])
        let (owner, room) = try await start(rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        owner.readerAttachments = library
        owner.origins = origins
        try await add(try await GroupFolder.reading(trip, from: library), owner, room)
        let docRoom = try #require(try await rows(owner, room).first).doc.room
        let group = try #require(owner.group(room))
        #expect(await owner.originalChanges(docRoom, in: group)?.isUpToDate == true)
        await library.set([drive(plain, "friday")], in: trip, folders: [])
        let plan = try #require(await owner.originalChanges(docRoom, in: group))
        #expect(plan.isDrive && plan.from == "Google Drive" && plan.changed.map(\.name) == ["Budget.pdf"])
    }

    @Test func oneFilesPlanHoldsOnlyThatFile() {
        let item = Shelf.file("A.pdf"), place = UUID(), other = UUID()
        var plan = GroupRefresh(room: "!r", folder: nil, isDrive: false)
        plan.changed = [place, other].map { .init(place: $0, item: item, name: "A.pdf", folder: [], expected: UUID(), newerBy: nil) }
        plan.gone = [.init(place: other, name: "B.pdf")]
        plan.new = [.init(item: item, folder: [])]
        let one = plan.only(place)
        #expect(one.changed.map(\.place) == [place] && one.gone.isEmpty && one.new.isEmpty)
    }

    @Test func aCommentOnAnOlderVersionSaysSo() {
        func version(_ author: String, _ day: Double) -> GroupFileVersion {
            GroupFileVersion(attachment: GroupDocAttachment(id: UUID(), filename: "a", byteCount: 1, location: "x", keyData: Data(), chunked: true),
                             author: author, date: Date(timeIntervalSince1970: day * 86_400))
        }
        let rows = GroupVersionRow.rows([version("priya", 1), version("mckay", 3)], comments: [Date(timeIntervalSince1970: 2 * 86_400)],
                                        own: "mckay", fromOwn: [], from: "your Reader", now: Date(timeIntervalSince1970: 4 * 86_400))
        #expect(rows.map(\.detail) == ["You", "priya · 1 comment"])
    }
}
