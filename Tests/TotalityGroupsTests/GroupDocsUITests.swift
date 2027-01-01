import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Group docs UI & uploads")
struct GroupDocsUITests {

    @Test func membersDontSeeNewAndCannotCreateHostedDocs() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        let groupRoomOpt = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let ownerGroupForInvite1 = try #require(owner.group(groupRoom))
        let invitedAdmin = await owner.invite("ana", as: .admin, to: ownerGroupForInvite1)
        #expect(invitedAdmin)
        let ownerGroupForInvite2 = try #require(owner.group(groupRoom))
        let invitedMember = await owner.invite("priya", as: .member, to: ownerGroupForInvite2)
        #expect(invitedMember)

        let ownerGroupAfterInvites = try #require(owner.group(groupRoom))
        let ownerCanCreate = owner.canCreateDocs(in: ownerGroupAfterInvites)
        #expect(ownerCanCreate)

        rooms.me = "ana"
        try await rooms.accept(groupRoom)
        let admin = GroupsModel(rooms: rooms)
        admin.docHosts = [
            .reader: StubGroupDocHost(docKind: .reader),
            .list: StubGroupDocHost(docKind: .list),
        ]
        await admin.load()
        let adminGroup = try #require(admin.group(groupRoom))
        let adminCanCreate = admin.canCreateDocs(in: adminGroup)
        #expect(adminCanCreate)

        rooms.me = "priya"
        try await rooms.accept(groupRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = admin.docHosts
        await member.load()
        let memberGroup = try #require(member.group(groupRoom))
        let memberCanCreate = member.canCreateDocs(in: memberGroup)
        #expect(!memberCanCreate)

        let memberAttempt = await member.createHostedDoc(kind: .reader, title: "Member Attempt", in: memberGroup)
        #expect(memberAttempt == nil)
    }

    @Test func restrictedDocsAreHiddenWhenUnreadableAndShownOnceGranted() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        let hosts: [GroupDocKind: any GroupDocHosting] = [
            .reader: StubGroupDocHost(docKind: .reader),
            .list: StubGroupDocHost(docKind: .list),
        ]
        owner.docHosts = hosts

        let groupRoomOpt = await owner.create(name: "Field Team", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let group0 = try #require(owner.group(groupRoom))
        let invitedPriya = await owner.invite("priya", as: .member, to: group0)
        #expect(invitedPriya)
        let group1 = try #require(owner.group(groupRoom))
        let topped = await owner.topUpDocPool(in: group1)
        #expect(topped)

        let group2 = try #require(owner.group(groupRoom))
        let publicRoomOpt = await owner.createHostedDoc(
            kind: .reader,
            title: "Shared Handbook",
            restricted: false,
            in: group2
        )
        let publicRoom = try #require(publicRoomOpt)

        let group3 = try #require(owner.group(groupRoom))
        let restrictedRoomOpt = await owner.createHostedDoc(
            kind: .reader,
            title: "Board Confidential",
            restricted: true,
            grants: GroupDocGrants(userGrants: [:]),
            in: group3
        )
        let restrictedRoom = try #require(restrictedRoomOpt)

        rooms.me = "priya"
        try await rooms.accept(groupRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = hosts
        await member.load()
        let memberGroup = try #require(member.group(groupRoom))
        await member.loadDocs(in: memberGroup)

        let initialState = member.docsLoadState[groupRoom]
        var initialRooms: [String] = []
        if case .ready(let rows) = initialState {
            initialRooms = rows.map(\.doc.room)
        }
        #expect(initialRooms == [publicRoom])

        // Owner grants Priya View access on the restricted doc.
        rooms.me = "mckay"
        await owner.load()
        let ownerGroupNow = try #require(owner.group(groupRoom))
        let restrictedListingOpt = ownerGroupNow.docs.first { $0.room == restrictedRoom }
        let restrictedListing = try #require(restrictedListingOpt)
        let granted = await owner.setDocAccess(
            restrictedListing,
            grants: GroupDocGrants(userGrants: ["priya": .view]),
            in: ownerGroupNow
        )
        #expect(granted)

        rooms.me = "priya"
        await member.load()
        let memberGroupAfter = try #require(member.group(groupRoom))
        await member.loadDocs(in: memberGroupAfter)

        let refreshedState = member.docsLoadState[groupRoom]
        var refreshedRooms: [String] = []
        var restrictedRow: GroupDocRowItem?
        if case .ready(let rows) = refreshedState {
            refreshedRooms = rows.map(\.doc.room)
            restrictedRow = rows.first { $0.doc.room == restrictedRoom }
        }
        #expect(refreshedRooms == [publicRoom, restrictedRoom])
        let row = try #require(restrictedRow)
        #expect(row.restricted)
        #expect(row.title == "Board Confidential")
        #expect(row.accessLevel == 0)
    }

    /// A book from the Reader reaches the group's Docs, and the plain copy made for it doesn't stay behind.
    @Test func aBookFromTheReaderIsAddedAndItsCopyRemoved() async throws {
        actor Library: ReaderAttachmentSource {
            nonisolated let module = ModuleID.reader
            nonisolated let kinds: Set<ContentKind> = [.file]
            private(set) var copies: [URL] = []
            private var offline = true
            func reconnect() { offline = false }
            func mailAttachments() -> [ReaderAttachment] { [] }
            func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) throws -> Data { throw ReaderAttachmentError.missing }
            func copy(_ item: ReaderAttachment) throws -> URL {
                if offline { throw URLError(.notConnectedToInternet) }
                let place = try ReaderCopies.place(named: item.filename)
                try Data("%PDF-1.7 Atlas".utf8).write(to: place)
                copies.append(place)
                return place
            }
        }
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Book club", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try #require(owner.group(room))))
        let id = UUID()
        let book = ReaderAttachment(
            ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: "Atlas")),
            filename: "Atlas.pdf", mimeType: "application/pdf", detail: "PDF", byteCount: 14
        )
        let library = Library()
        owner.folderPause = .milliseconds(5)
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        owner.jobs = jobs
        owner.startReaderUpload(book, source: library, in: try #require(owner.group(room)))
        let task = try #require(owner.docUploadTasks[room])
        for _ in 0..<1000 where owner.waitingFiles.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.waitingFiles.count == 1)
        let job = try #require(jobs.jobs.first)
        #expect(job.state == .waiting)
        #expect(await library.copies.isEmpty)
        await library.reconnect()
        let added = await task.value
        #expect(owner.waitingFiles.isEmpty)
        #expect(await library.copies.count == 1)
        #expect(jobs.job(job.id)?.state == .finished)
        #expect(added != nil)
        #expect(owner.docUploadState[room] == nil)
        // One that fails leaves no plain copy either: Try again makes another from the Reader.
        _ = await owner.topUpDocPool(in: try #require(owner.group(room)))
        rooms.uploadBlobHandler = { _, _ in throw SharedRoomError.failed("File refused") }
        #expect(await owner.addFromReader(book, source: library, in: try #require(owner.group(room))) == nil)
        let copies = await library.copies
        #expect(copies.count == 2)
        #expect(!FileManager.default.fileExists(atPath: copies[0].path))
        #expect(!FileManager.default.fileExists(atPath: copies[1].path))
        rooms.uploadBlobHandler = nil
        owner.startRetryUpload(in: try #require(owner.group(room)))
        #expect(await owner.docUploadTasks[room]?.value != nil)
        #expect(await library.copies.count == 3)
        #expect(owner.docUploadState[room] == nil && owner.readerUploads[room] == nil)
        #expect(owner.readerAdds[room]?.isDone == true)
    }

    @Test func titlesNeverAppearInAnyGroupRoomPost() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [
            .reader: StubGroupDocHost(docKind: .reader),
            .list: StubGroupDocHost(docKind: .list),
        ]

        let groupRoomOpt = await owner.create(name: "Audit", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let group0 = try #require(owner.group(groupRoom))
        let topped = await owner.topUpDocPool(in: group0)
        #expect(topped)

        let readerTitle = "Q4 Payroll Plan"
        let listTitle = "Board Prep Checklist"
        let uploadName = "confidential-audit.pdf"
        let uploadCaption = "Private salary schedule"

        let group1 = try #require(owner.group(groupRoom))
        let r1 = await owner.createHostedDoc(kind: .reader, title: readerTitle, in: group1)
        #expect(r1 != nil)

        let group2 = try #require(owner.group(groupRoom))
        let r2 = await owner.createHostedDoc(kind: .list, title: listTitle, in: group2)
        #expect(r2 != nil)

        let groupForRefill = try #require(owner.group(groupRoom))
        let refilled = await owner.topUpDocPool(in: groupForRefill)
        #expect(refilled)

        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent(uploadName)
        try Data("Encrypted attachment content".utf8).write(to: tempFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let group3 = try #require(owner.group(groupRoom))
        let r3 = await owner.uploadFile(tempFile, caption: uploadCaption, in: group3)
        #expect(r3 != nil)

        let timeline = rooms.rooms[groupRoom]?.timeline ?? []
        var leakedSecret = false
        var nonNilPostName = false
        for event in timeline {
            if case .post(_, _, _, let body) = event {
                if body.contains(readerTitle) || body.contains(listTitle)
                    || body.contains(uploadName) || body.contains(uploadCaption) {
                    leakedSecret = true
                }
                if let post = GroupPost.decode(body), post.kind == .doc, post.name != nil {
                    nonNilPostName = true
                }
            }
        }
        #expect(!leakedSecret)
        #expect(!nonNilPostName)

        let finalGroup = try #require(owner.group(groupRoom))
        await owner.loadDocs(in: finalGroup)
        var loadedTitles: [String] = []
        if case .ready(let rows) = owner.docsLoadState[groupRoom] {
            loadedTitles = rows.map(\.title)
        }
        let expectedTitles = [readerTitle, listTitle, uploadName]
        #expect(loadedTitles == expectedTitles)
    }

    @Test func uploadCancelClaimsNoPoolRoom() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]

        let groupRoomOpt = await owner.create(name: "Uploads", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let group0 = try #require(owner.group(groupRoom))
        let topped = await owner.topUpDocPool(in: group0)
        #expect(topped)
        let initialPoolCount = owner.group(groupRoom)?.docPool.count ?? 0
        #expect(initialPoolCount == 2)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancel-\(UUID().uuidString.lowercased()).txt")
        try Data("Local file to cancel".utf8).write(to: tempFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let startedContinuationBox = SendableBox<CheckedContinuation<Void, Never>?>(nil)
        rooms.uploadBlobHandler = { _, progress in
            progress(0.25)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let waiter = startedContinuationBox.take()
                waiter?.resume()
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    cont.resume()
                }
            }
            try Task.checkCancellation()
            return "mxc://usetotality.com/never"
        }

        let startedWaiter = Task { @MainActor in
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                startedContinuationBox.set(cont)
            }
        }

        let group1 = try #require(owner.group(groupRoom))
        owner.startFileUpload(tempFile, caption: nil, in: group1)
        await startedWaiter.value

        let stateWhileUploading = owner.docUploadState[groupRoom]
        var isUploading = false
        if case .uploading = stateWhileUploading {
            isUploading = true
        }
        #expect(isUploading)

        owner.cancelUpload(in: group1)
        try await Task.sleep(for: .milliseconds(50))

        await owner.load()
        let groupAfter = try #require(owner.group(groupRoom))
        let docsAfterCancel = groupAfter.docs.count
        let poolAfterCancel = groupAfter.docPool.count
        let uploadStateAfterCancel = owner.docUploadState[groupRoom]
        #expect(docsAfterCancel == 0)
        #expect(poolAfterCancel == initialPoolCount)
        #expect(uploadStateAfterCancel == nil)
    }

    @Test func cancellingWhileWaitingNeverResumes() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Receipts", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try #require(owner.group(room))))
        let group = try #require(owner.group(room))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try Data("Receipt".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let calls = UploadCounter()
        rooms.uploadBlobHandler = { _, _ in
            calls.count()
            throw URLError(.networkConnectionLost)
        }
        owner.startFileUpload(file, in: group)
        let task = try #require(owner.docUploadTasks[room])
        for _ in 0..<1000 where owner.waitingFiles.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.waitingFiles.count == 1)
        owner.cancelUpload(in: group)
        rooms.uploadBlobHandler = nil
        #expect(await task.value == nil)
        #expect(calls.calls == 1)
        #expect(owner.waitingFiles.isEmpty)
        #expect(owner.docUploadState[room] == nil)
        #expect(owner.group(room)?.docPool.count == group.docPool.count)
        #expect(owner.group(room)?.docs.isEmpty == true)
    }

    @Test(arguments: [true, false])
    func lostSignalResumesOnceAndOnlyRefusalNeedsRetry(offline: Bool) async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]

        let groupRoomOpt = await owner.create(name: "Receipts", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let group0 = try #require(owner.group(groupRoom))
        let topped = await owner.topUpDocPool(in: group0)
        #expect(topped)

        let originalText = "Top secret invoice payload 12345"
        let originalData = Data(originalText.utf8)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("receipt-\(UUID().uuidString.lowercased()).txt")
        try originalData.write(to: tempFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let group1 = try #require(owner.group(groupRoom))
        // Hold off the owner's automatic refill so we can count exactly what the upload consumed.
        owner.toppingUpPoolRooms.insert(groupRoom)
        defer { owner.toppingUpPoolRooms.remove(groupRoom) }
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        owner.jobs = jobs
        owner.folderPause = .milliseconds(5)
        let connected = SendableBox(false)
        let sent = UploadCounter()
        let attempts = UploadCounter()
        let firstBytes = SendableBox<Data?>(nil)
        let ciphertextBox = SendableBox<Data?>(nil)
        let locationBox = SendableBox<String?>(nil)
        rooms.uploadBlobHandler = { sealedURL, progress in
            let bytes = try Data(contentsOf: sealedURL)
            if !connected.get() {
                attempts.count()
                if firstBytes.get() == nil { firstBytes.set(bytes) }
                if offline { throw SharedRoomError.unavailable("Offline") }
                throw SharedRoomError.failed("File refused")
            }
            sent.count()
            ciphertextBox.set(bytes)
            progress(1)
            let location = "mxc://usetotality.com/retry-\(UUID().uuidString.lowercased())"
            locationBox.set(location)
            return location
        }

        let upload: Task<String?, Never>?
        if offline {
            owner.startFileUpload(tempFile, caption: "Parking receipt", in: group1)
            upload = try #require(owner.docUploadTasks[groupRoom])
            // Stay offline beyond the old three retries.
            for _ in 0..<1000 where attempts.calls < 5 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(attempts.calls >= 5)
            #expect(owner.waitingFiles.count == 1)
            #expect(jobs.jobs.first?.state == .waiting)
            let job = try #require(jobs.jobs.first)
            #expect(jobs.controls(of: job.id).retry == nil)
            #expect(jobs.controls(of: job.id).cancel != nil)
            #expect(await owner.retryUpload(in: group1) == nil)
        } else {
            upload = nil
            let firstAttempt = await owner.uploadFile(tempFile, caption: "Parking receipt", in: group1)
            #expect(firstAttempt == nil)

            let failedState = owner.docUploadState[groupRoom]
            var failedName = ""
            var failedHeadline: String?
            if case .failed(_, let filename, _, _, _) = failedState {
                failedName = filename
                failedHeadline = failedState?.failureHeadline
            }
            #expect(failedName == tempFile.lastPathComponent)
            let expectedHeadline = "\(tempFile.lastPathComponent) couldn’t upload. The original is still on your phone."
            #expect(failedHeadline == expectedHeadline)
        }
        #expect(FileManager.default.fileExists(atPath: tempFile.path))
        await owner.load()
        #expect(owner.group(groupRoom)?.docPool.count == 2)
        #expect(owner.group(groupRoom)?.docs.isEmpty == true)
        // The bytes get through, but the group is unreachable when it's time to claim a room.
        if offline {
            rooms.historyReads.removeAll()
            rooms.failHistory = [groupRoom]
        }
        connected.set(true)
        let retryRoomOpt: String?
        if let upload {
            for _ in 0..<1000 where sent.calls == 0 || !rooms.historyReads.contains(groupRoom) || owner.waitingFiles.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(rooms.historyReads.contains(groupRoom))
            #expect(sent.calls == 1)
            #expect(jobs.jobs.first?.state == .waiting)
            #expect(owner.group(groupRoom)?.docs.isEmpty == true)
            rooms.failHistory = []
            retryRoomOpt = await upload.value
            #expect(owner.waitingFiles.isEmpty)
            #expect(jobs.jobs.first?.state == .finished)
            #expect(firstBytes.get() == ciphertextBox.get())
        } else {
            retryRoomOpt = await owner.retryUpload(in: group1)
            #expect(firstBytes.get() != ciphertextBox.get())
        }
        #expect(await owner.retryUpload(in: group1) == nil)
        #expect(sent.calls == 1)
        let retryRoom = try #require(retryRoomOpt)
        #expect(owner.docUploadState[groupRoom] == nil)

        await owner.load()
        let groupAfterRetry = try #require(owner.group(groupRoom))
        #expect(groupAfterRetry.docPool.count == 1)
        let originalRooms = Set(group1.docPool.map(\.room))
        #expect(originalRooms.contains(retryRoom))
        #expect(Set(groupAfterRetry.docPool.map(\.room)) == originalRooms.subtracting([retryRoom]))
        #expect(groupAfterRetry.docs.count == 1)

        let ciphertext = try #require(ciphertextBox.get())
        let uploadedLocation = locationBox.get()
        let plaintextDiffersFromCiphertext = ciphertext != originalData
        #expect(plaintextDiffersFromCiphertext)

        let docListingOpt = groupAfterRetry.docs.first { $0.room == retryRoom }
        let docListing = try #require(docListingOpt)
        let docState = try await owner.readDoc(docListing, in: groupAfterRetry)
        let attachments = docState.replay.sanitizedHistory.events.compactMap { event -> GroupDocAttachment? in
            guard case .post(_, _, _, let body) = event,
                  let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let blocks = json["blocks"] as? [[String: Any]] else {
                return nil
            }
            for block in blocks {
                if let text = block["text"] as? String,
                   let parsed = GroupDocAttachmentCrypto.parseBlock(text) {
                    return parsed
                }
            }
            return nil
        }
        let attachment = try #require(attachments.first)
        #expect(attachment.filename == tempFile.lastPathComponent)
        #expect(attachment.caption == "Parking receipt")
        #expect(attachment.location == uploadedLocation)

        let openedFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("opened-\(UUID().uuidString.lowercased()).txt")
        defer { try? FileManager.default.removeItem(at: openedFile) }
        let sealed = try await GroupDocAttachmentCrypto.fetch(attachment) { _ in ciphertext }
        defer { try? FileManager.default.removeItem(at: sealed) }
        try GroupDocAttachmentCrypto.open(sealed, attachment: attachment, to: openedFile)
        let decryptedData = try Data(contentsOf: openedFile)
        #expect(decryptedData == originalData)
    }

    @Test func hostRegistryDispatchesByDocKind() throws {
        let readerHost = StubGroupDocHost(docKind: .reader)
        let listHost = StubGroupDocHost(docKind: .list)
        let registry = try ModuleRegistry(handlers: [], groupDocHosts: [readerHost, listHost])

        let resolvedReader = try #require(registry.groupDocHost(for: .reader))
        let resolvedList = try #require(registry.groupDocHost(for: .list))
        #expect(resolvedReader.docKind == .reader)
        #expect(resolvedList.docKind == .list)

        var threwDuplicate = false
        do {
            _ = try ModuleRegistry(handlers: [], groupDocHosts: [readerHost, StubGroupDocHost(docKind: .reader)])
        } catch let error as ModuleRegistryError {
            threwDuplicate = (error == .duplicateGroupDocKind(.reader))
        }
        #expect(threwDuplicate)
    }

    @Test func ownerAndAdminDocsAreNotVoidedByDoubleReplay() async throws {
        let rooms = FakeRooms(me: "mckay")
        let hosts: [GroupDocKind: any GroupDocHosting] = [
            .reader: StubGroupDocHost(docKind: .reader),
            .list: StubGroupDocHost(docKind: .list),
        ]
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = hosts

        let groupRoomOpt = await owner.create(name: "Editorial", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let group0 = try #require(owner.group(groupRoom))
        let invitedAna = await owner.invite("ana", as: .admin, to: group0)
        #expect(invitedAna)
        let group1 = try #require(owner.group(groupRoom))
        let topped = await owner.topUpDocPool(in: group1)
        #expect(topped)

        let group2 = try #require(owner.group(groupRoom))
        let ownerDocRoomOpt = await owner.createHostedDoc(kind: .reader, title: "Owner Plan", in: group2)
        let ownerDocRoom = try #require(ownerDocRoomOpt)

        rooms.me = "ana"
        try await rooms.accept(groupRoom)
        let admin = GroupsModel(rooms: rooms)
        admin.docHosts = hosts
        await admin.load()
        let adminGroup = try #require(admin.group(groupRoom))
        let adminDocRoomOpt = await admin.createHostedDoc(kind: .reader, title: "Admin Plan", in: adminGroup)
        let adminDocRoom = try #require(adminDocRoomOpt)

        rooms.me = "mckay"
        await owner.load()
        await owner.poolTopUpTask?.value
        let reloadedOwnerGroup = try #require(owner.group(groupRoom))
        await owner.loadDocs(in: reloadedOwnerGroup)

        var loadedRows: [GroupDocRowItem] = []
        if case .ready(let rows) = owner.docsLoadState[groupRoom] {
            loadedRows = rows
        }
        let ownerRowOpt = loadedRows.first { $0.doc.room == ownerDocRoom }
        let adminRowOpt = loadedRows.first { $0.doc.room == adminDocRoom }
        let ownerRow = try #require(ownerRowOpt)
        let adminRow = try #require(adminRowOpt)
        #expect(ownerRow.title == "Owner Plan")
        #expect(ownerRow.preview.isComplete)
        #expect(adminRow.title == "Admin Plan")
        #expect(adminRow.preview.isComplete)

        let liveAdminState = try await owner.openDocState(adminRow.doc, in: reloadedOwnerGroup)
        #expect(!liveAdminState.state.replay.isVoided)
        #expect(liveAdminState.state.replay.isComplete)
        #expect(liveAdminState.accessLevel == 100)

        let timelineBeforeSnap = rooms.rooms[adminDocRoom]?.timeline.count ?? 0
        try await owner.postDocSnapshotIfPossible(adminRow.doc, in: reloadedOwnerGroup)
        let timelineAfterSnap = rooms.rooms[adminDocRoom]?.timeline.count ?? 0
        #expect(timelineAfterSnap > timelineBeforeSnap)
    }

    @Test func aMemberWithoutTheKeyAsksForTheDocAndTheOwnerSendsIt() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let made = await owner.create(name: "Trail Crew", template: .empty, showStatus: false)
        let groupRoom = try #require(made)
        let invited = await owner.invite("ana", as: .member, to: try #require(owner.group(groupRoom)))
        #expect(invited)
        await owner.load()
        await owner.poolTopUpTask?.value
        let created = await owner.createHostedDoc(kind: .reader, title: "Ridge route", in: try #require(owner.group(groupRoom)))
        let docRoom = try #require(created)
        rooms.loseKeys(of: "ana", in: docRoom)
        // As on two real phones: what says the doc is this group's got through, and its words didn't.
        try await rooms.post(GroupPost.docBinding(to: groupRoom).encoded(), to: docRoom)

        rooms.me = "ana"
        try await rooms.accept(groupRoom)
        try await rooms.accept(docRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        await member.loadDocs(in: try #require(member.group(groupRoom)))
        guard case .ready(let locked) = member.docsLoadState[groupRoom] else {
            Issue.record("The member sees no docs: \(String(describing: member.docsLoadState[groupRoom]))")
            return
        }
        #expect(locked.first?.preview.isComplete == false)
        let asked = rooms.rooms[docRoom]?.timeline.count
        // Asking once is enough.
        await member.loadDocs(in: try #require(member.group(groupRoom)))
        #expect(rooms.rooms[docRoom]?.timeline.count == asked)

        rooms.me = "mckay"
        #expect(owner.docChanges[docRoom] == nil)
        owner.posted(in: docRoom)
        #expect(owner.docChanges[docRoom] == 1)
        await owner.loadDocs(in: try #require(owner.group(groupRoom)))
        let answered = rooms.rooms[docRoom]?.timeline.count
        await owner.loadDocs(in: try #require(owner.group(groupRoom)))
        #expect(rooms.rooms[docRoom]?.timeline.count == answered)

        rooms.me = "ana"
        await member.loadDocs(in: try #require(member.group(groupRoom)))
        guard case .ready(let opened) = member.docsLoadState[groupRoom] else { Issue.record("no docs"); return }
        #expect(opened.first?.preview.isComplete == true)
        #expect(opened.first?.title == "Ridge route")
    }

    @Test func ownerLoadAndDocsAppearTopUpPoolAndNonOwnerDoesNot() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]

        let groupRoomOpt = await owner.create(name: "Pool Check", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)
        let createdGroup = try #require(owner.group(groupRoom))
        #expect(createdGroup.docPool.isEmpty)
        let invitedAna = await owner.invite("ana", as: .admin, to: createdGroup)
        #expect(invitedAna)

        // Non-owner load never creates pool rooms.
        rooms.me = "ana"
        try await rooms.accept(groupRoom)
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        await admin.poolTopUpTask?.value
        let adminGroup = try #require(admin.group(groupRoom))
        #expect(adminGroup.docPool.isEmpty)
        let adminHasPool = admin.hasAvailablePoolRoom(in: adminGroup)
        #expect(!adminHasPool)

        // Owner load automatically tops up the pool to two rooms off the main work path.
        rooms.me = "mckay"
        await owner.load()
        await owner.poolTopUpTask?.value
        let ownerGroup = try #require(owner.group(groupRoom))
        #expect(ownerGroup.docPool.count == 2)
        let ownerHasPool = owner.hasAvailablePoolRoom(in: ownerGroup)
        #expect(ownerHasPool)

        // Claiming one pool room and calling ensureDocPoolTopUp refills back to two.
        let claimedOpt = await owner.createDoc(kind: .reader, in: ownerGroup)
        #expect(claimedOpt != nil)
        let afterCreateGroup = try #require(owner.group(groupRoom))
        #expect(afterCreateGroup.docPool.count == 1)
        owner.ensureDocPoolTopUp(in: afterCreateGroup)
        await owner.poolTopUpTask?.value
        let refilledGroup = try #require(owner.group(groupRoom))
        #expect(refilledGroup.docPool.count == 2)
    }

    @Test func uploadChecksPoolBeforeSealingAndRetryAfterClaimFinishesSameRoom() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]

        let groupRoomOpt = await owner.create(name: "Contracts", template: .empty, showStatus: false)
        let groupRoom = try #require(groupRoomOpt)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("contract-\(UUID().uuidString.lowercased()).pdf")
        try Data("Signed PDF bytes".utf8).write(to: tempFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let uploads = UploadCounter()
        rooms.uploadBlobHandler = { sealedURL, progress in
            uploads.count()
            _ = try Data(contentsOf: sealedURL)
            progress(1)
            return "mxc://usetotality.com/contract-\(UUID().uuidString.lowercased())"
        }

        // 1. Empty pool rejects upload before sealing or uploading ciphertext.
        let emptyGroup = try #require(owner.group(groupRoom))
        let emptyAttempt = await owner.uploadFile(tempFile, caption: "MSA", in: emptyGroup)
        #expect(emptyAttempt == nil)
        #expect(uploads.calls == 0)
        #expect(owner.docUploadState[groupRoom] == nil)

        // 2. Top up pool, then fail rotation after claiming the first pool room.
        let topped = await owner.topUpDocPool(in: emptyGroup)
        #expect(topped)
        let groupReady = try #require(owner.group(groupRoom))
        let poolRooms = groupReady.docPool.map(\.room)
        #expect(poolRooms.count == 2)
        let firstPool = poolRooms[0]
        let secondPool = poolRooms[1]

        rooms.failRotate = [firstPool]
        let failedAfterClaim = await owner.uploadFile(tempFile, caption: "MSA", in: groupReady)
        #expect(failedAfterClaim == nil)
        #expect(uploads.calls > 0)
        #expect(owner.docUploadState[groupRoom] == nil)

        let groupAfterFailure = try #require(owner.group(groupRoom))
        let claimedDocRooms = groupAfterFailure.docs.map(\.room)
        let remainingPoolRooms = groupAfterFailure.docPool.map(\.room)
        #expect(claimedDocRooms == [firstPool])
        #expect(remainingPoolRooms == [secondPool])

        let firstPoolTimeline = rooms.rooms[firstPool]?.timeline ?? []
        var wroteDocPayload = false
        for event in firstPoolTimeline {
            if case .post(_, _, _, let body) = event, body.contains(tempFile.lastPathComponent) {
                wroteDocPayload = true
            }
        }
        #expect(!wroteDocPayload)

        var incompleteRows: [GroupDocRowItem] = []
        if case .ready(let rows) = owner.docsLoadState[groupRoom] {
            incompleteRows = rows
        }
        let incompleteRowOpt = incompleteRows.first { $0.doc.room == firstPool }
        let incompleteRow = try #require(incompleteRowOpt)
        #expect(!incompleteRow.preview.isComplete)
        #expect(incompleteRow.canRetryIncomplete)

        // 3. Retry finishes the SAME claimed room without touching the second pool room.
        rooms.failRotate = []
        let retriedRoomOpt = await owner.retryIncompleteDoc(incompleteRow.doc, in: groupAfterFailure)
        let retriedRoom = try #require(retriedRoomOpt)
        #expect(retriedRoom == firstPool)

        let groupAfterRetry = try #require(owner.group(groupRoom))
        #expect(groupAfterRetry.docs.map(\.room) == [firstPool])
        #expect(groupAfterRetry.docPool.map(\.room) == [secondPool])

        var finishedRows: [GroupDocRowItem] = []
        if case .ready(let rows) = owner.docsLoadState[groupRoom] {
            finishedRows = rows
        }
        let finishedRowOpt = finishedRows.first { $0.doc.room == firstPool }
        let finishedRow = try #require(finishedRowOpt)
        #expect(finishedRow.preview.isComplete)
        #expect(!finishedRow.canRetryIncomplete)
        #expect(finishedRow.title == tempFile.lastPathComponent)
    }

    @Test func aFileRestrictedBeforeItsFinishedStaysRestricted() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.folderPause = .milliseconds(1)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Contracts", template: .empty, showStatus: false))
        try await rooms.invite("sam", level: GroupRole.member.rawValue, to: room)
        rooms.me = "sam"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try #require(owner.group(room))))

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data("Signed PDF bytes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let ready = try #require(owner.group(room))
        let docRoom = try #require(ready.docPool.first?.room)
        rooms.failRotate = [docRoom]
        #expect(await owner.uploadFile(file, in: ready) == nil)
        #expect(owner.pendingIncompleteDocs[docRoom]?.restricted == false)
        rooms.failRotate = []

        // Another phone of theirs keeps sam out of it before this one finishes it.
        let other = GroupsModel(rooms: rooms)
        await other.load()
        let seen = try #require(other.group(room))
        let doc = try #require(seen.docs.first { $0.room == docRoom })
        // Even while this one is being left with the old access already read.
        owner.accessLasts = .zero
        rooms.beforeFreshMembers = { _ in
            rooms.beforeFreshMembers = nil
            await owner.leave(within: .zero)
            #expect(await other.restrict(doc, grants: GroupDocGrants(userGrants: ["sam": .noAccess]), in: seen))
            owner.cameBack()
        }
        #expect(await owner.retryIncompleteDoc(doc, in: ready) == nil)
        #expect(rooms.rooms[docRoom]?.joined.contains("sam") == false && rooms.rooms[docRoom]?.invited.contains("sam") == false)

        #expect(await owner.retryIncompleteDoc(doc, in: ready) == docRoom)
        #expect(owner.group(room)?.docs.first { $0.room == docRoom }?.restricted == true)
        let made = try #require(rooms.rooms[docRoom])
        #expect(!made.joined.contains("sam") && !made.invited.contains("sam"))
    }
}

private final class SendableBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }

    func take() -> Value where Value == CheckedContinuation<Void, Never>? {
        lock.withLock {
            let current = value
            value = nil
            return current
        }
    }
}

struct StubGroupDocHost: GroupDocHosting, Sendable {
    let docKind: GroupDocKind
    var rescue: (@MainActor @Sendable (String, String) -> Bool)? = nil

    @MainActor func keepPrivateCopy(title: String, text: String) async -> Bool {
        rescue?(title, text) ?? false
    }

    private struct Envelope: Codable {
        var v: Int = 1
        var kind: String
        var docID: UUID?
        var title: String?
        var blocks: [Block]?
        var list: List?

        struct Block: Codable {
            var id: UUID = UUID()
            var order: Double
            var text: String
            var rev: Int = 1
            var deleted: Bool = false
        }

        struct List: Codable {
            var id: UUID
            var name: String
        }
    }

    func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        var title = docKind == .reader ? "Untitled" : "Shared list"
        var itemID = replay.docID
        var folder: [String] = []
        for event in replay.sanitizedHistory.events {
            guard case .post(_, _, _, let body) = event,
                  let data = body.data(using: .utf8),
                  let env = try? JSONDecoder().decode(Envelope.self, from: data) else { continue }
            if let list = env.list {
                itemID = list.id
                if !list.name.isEmpty { title = list.name }
            }
            if let t = env.title, !t.isEmpty { title = t }
            if let id = env.docID { itemID = id }
            if let file = env.blocks?.compactMap({ GroupDocAttachmentCrypto.parseBlock($0.text) }).first {
                folder = GroupDocAttachment.shownFolder(file.folder)
            }
        }
        return GroupDocPreview(
            docID: itemID,
            title: title,
            isComplete: replay.isComplete && !replay.isVoided,
            isClosed: replay.isClosed,
            hasUnreadable: replay.hasUnreadable,
            folder: folder
        )
    }

    func export(room: String, replay: GroupDocReplay) -> GroupDocExport? {
        let title = preview(room: room, replay: replay).title
        return GroupDocExport(title: title, fileExtension: "md", text: "# \(title)\n")
    }

    func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, replay.isComplete, !replay.isClosed, let id = replay.docID else {
            return []
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if docKind == .reader {
            let env = Envelope(kind: "snapshot", docID: id, title: preview(room: room, replay: replay).title, blocks: [])
            return [String(decoding: try encoder.encode(env), as: UTF8.self)]
        } else {
            let env = Envelope(kind: "snapshot", docID: id, list: Envelope.List(id: id, name: preview(room: room, replay: replay).title))
            return [String(decoding: try encoder.encode(env), as: UTF8.self)]
        }
    }

    func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        let id = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if docKind == .reader {
            let env = Envelope(kind: "doc", docID: id, title: title, blocks: [])
            return (id, [String(decoding: try encoder.encode(env), as: UTF8.self)])
        } else {
            let env = Envelope(kind: "list", docID: nil, list: Envelope.List(id: id, name: title))
            return (id, [String(decoding: try encoder.encode(env), as: UTF8.self)])
        }
    }

    func initialPayloads(for attachment: GroupDocAttachment) async throws -> (docID: UUID, payloads: [String]) {
        let id = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let env = Envelope(
            kind: "doc",
            docID: id,
            title: attachment.filename,
            blocks: [Envelope.Block(order: 1, text: try GroupDocAttachmentCrypto.blockText(for: attachment))]
        )
        return (id, [String(decoding: try encoder.encode(env), as: UTF8.self)])
    }

    func files(room: String, replay: GroupDocReplay) -> [GroupDocFile]? {
        var blocks: [UUID: Envelope.Block] = [:]
        for case .post(_, _, _, let body) in replay.sanitizedHistory.events {
            for block in (try? JSONDecoder().decode(Envelope.self, from: Data(body.utf8)))?.blocks ?? [] where block.rev >= blocks[block.id]?.rev ?? 0 {
                blocks[block.id] = block
            }
        }
        let files = blocks.values.filter { !$0.deleted }.sorted { $0.order < $1.order }.compactMap { block in
            GroupDocAttachmentCrypto.parseBlock(block.text).flatMap { $0.inFolderDoc == true ? GroupDocFile(id: block.id, attachment: $0, place: block.order) : nil }
        }
        return files.isEmpty && !blocks.values.contains { $0.text == GroupDocAttachmentCrypto.removedFile } ? nil : files
    }

    private func blocks(_ files: [GroupDocAttachment], _ places: [Double]) throws -> [Envelope.Block] {
        try zip(files, places).map { Envelope.Block(id: $0.id, order: $1, text: try GroupDocAttachmentCrypto.blockText(for: $0)) }
    }

    func initialPayloads(folder name: String, files: [GroupDocAttachment], places: [Double]) throws -> (docID: UUID, payloads: [String]) {
        let id = UUID()
        // In two posts, as a big one is.
        let env = Envelope(kind: "doc", docID: id, title: name, blocks: try blocks(Array(files.prefix(1)), places))
        let rest = files.count > 1 ? try payloads(adding: Array(files.dropFirst()), places: Array(places.dropFirst()), to: id) : []
        return (id, [String(decoding: try JSONEncoder().encode(env), as: UTF8.self)] + rest)
    }

    func payloads(adding files: [GroupDocAttachment], places: [Double], to docID: UUID) throws -> [String] {
        let env = Envelope(kind: "blocks", docID: docID, blocks: try blocks(files, places))
        return [String(decoding: try JSONEncoder().encode(env), as: UTF8.self)]
    }

    func payloads(removing files: [UUID], room: String, replay: GroupDocReplay) throws -> [String] {
        let env = Envelope(kind: "blocks", docID: replay.docID, blocks: files.map { Envelope.Block(id: $0, order: 0, text: GroupDocAttachmentCrypto.removedFile, rev: 9, deleted: true) })
        return [String(decoding: try JSONEncoder().encode(env), as: UTF8.self)]
    }

    @MainActor
    func view(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        AnyView(EmptyView())
    }
}

/// Counts fake uploads from the rooms' background closure.
private final class UploadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var calls: Int { lock.withLock { value } }
    func count() { lock.withLock { value += 1 } }
}
