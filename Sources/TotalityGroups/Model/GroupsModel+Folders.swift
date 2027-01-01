import Foundation
import TotalityCore
#if canImport(UIKit)
import UIKit
#endif

/// A folder someone chose for a group's Docs, from the Reader, a linked Google Drive or this iPhone's files.
struct GroupFolder: Identifiable, Sendable {
    struct File: Identifiable, Sendable {
        var id = UUID()
        var item: ReaderAttachment?
        /// Where it goes among the folder's others.
        var place = 0.0
        /// Set when this replaces a file the doc has, not adds one.
        var replaces: Replaces?
        let name: String
        /// The folders it's in, the chosen one first.
        let folder: [String]
        /// Makes a plain copy in `ReaderCopies` for the upload to seal. Whoever asked removes it.
        let copy: @MainActor @Sendable () async throws -> URL
    }

    struct Replaces: Codable, Sendable {
        let place: UUID
        /// The file there that the person was shown.
        let expected: UUID
    }
    /// What an original was when it was copied to be sent.
    struct Mark: Codable, Sendable {
        let stamp: String
        let hash: String?
    }

    enum Problem: Error { case empty }

    let id = UUID()
    let name: String
    var files: [File]
    /// Files left out because one of the same name is in that folder of the group's Docs already.
    var known = 0
    var bookmark: Data?
    /// The Reader or Drive folder this is, so it can be looked at again.
    var source: ReaderPlace?

    /// Everything in a folder of the Reader or Google Drive, folders inside it included.
    static func reading(_ place: ReaderPlace, from source: any ReaderAttachmentSource,
                        found: (@MainActor (Int) -> Void)? = nil) async throws -> GroupFolder {
        let chosen = place
        var files: [File] = [], left = [(place, [place.title])], seen = Set<String>(), taken = Set<UUID>()
        while !left.isEmpty {
            try Task.checkCancellation()
            let (place, path) = left.removeFirst()
            // A folder in Google Drive can hold itself.
            guard seen.insert(place.origin ?? place.id.uuidString).inserted else { continue }
            let page = try await source.wholePage(in: place)
            // One file in Google Drive can be in two places.
            files += page.files.filter { taken.insert($0.id).inserted }.map { item in
                File(item: item, name: item.filename, folder: path) { try await source.copy(item) }
            }
            left += page.folders.map { ($0, path + [$0.title]) }
            if !left.isEmpty { await found?(files.count) }
        }
        guard !files.isEmpty else { throw Problem.empty }
        return GroupFolder(name: place.title, files: files, source: chosen)
    }

    /// Everything in a folder of this iPhone's files. It stays open to read for as long as any of its files is wanted.
    static func reading(_ url: URL) async throws -> GroupFolder {
        let access = FolderAccess(url)
        let found = try await Task.detached(priority: .userInitiated) { try Self.contents(of: url) }.value
        let files = found.map { file, folder in
            File(name: file.lastPathComponent, folder: folder) { try await access.copy(file, inside: folder.dropFirst()) }
        }
        return GroupFolder(name: url.lastPathComponent, files: files, bookmark: try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil))
    }

    private static func contents(of url: URL) throws -> [(URL, [String])] {
        var files: [(URL, [String])] = [], left = [(url, [url.lastPathComponent])]
        while !left.isEmpty {
            let (folder, path) = left.removeFirst()
            try Task.checkCancellation()
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
            let inside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for file in inside {
                // Neither for a link, so nothing outside the folder is ever read.
                let kind = try file.resourceValues(forKeys: Set(keys))
                if kind.isRegularFile == true { files.append((file, path)) }
                if kind.isDirectory == true, kind.isPackage != true { left.append((file, path + [file.lastPathComponent])) }
            }
        }
        guard !files.isEmpty else { throw Problem.empty }
        return files
    }
}

/// Keeps a folder from the Files app open to read until nothing needs it.
private final class FolderAccess: Sendable {
    private let url: URL
    private let isOpen: Bool

    init(_ url: URL) {
        self.url = url
        isOpen = url.startAccessingSecurityScopedResource()
    }

    deinit { if isOpen { url.stopAccessingSecurityScopedResource() } }

    /// Waits for a file that's only in iCloud to come down.
    func copy(_ file: URL, inside folders: ArraySlice<String>) async throws -> URL {
        try await Task.detached(priority: .userInitiated) { [self] in
            try withExtendedLifetime(self) {
                let place = try ReaderCopies.place(named: file.lastPathComponent)
                var refused: NSError?, result: Result<Void, any Error> = .success(())
                NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &refused) { found in
                    result = Result {
                        // Read a while after it was listed: a link put in its place since then could lead anywhere.
                        let expected = (folders + [file.lastPathComponent]).reduce(url.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
                        guard found.resolvingSymlinksInPath().path == expected.path,
                              try found.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw ReaderAttachmentError.changed }
                        try FileManager.default.copyItem(at: found, to: place)
                    }
                }
                do {
                    if let refused { throw refused }
                    try result.get()
                    return place
                } catch {
                    ReaderCopies.remove(place)
                    throw error
                }
            }
        }.value
    }
}

/// A folder on its way into a group's Docs, several files at a time.
struct GroupFolderUpload: Identifiable, Sendable {
    let id: UUID
    let name: String
    let total: Int
    /// Everything not in the group yet, whether it's on its way or not.
    var left: [GroupFolder.File]
    var bookmark: Data?
    /// Files that are on the server, sealed, but not in the group's doc yet. Trying again doesn't send them again.
    var sent: [UUID: GroupDocAttachment] = [:]
    /// How much of each file that's on its way has been sent.
    var parts: [UUID: Double] = [:]
    /// Files that couldn't be read where they are, by name.
    var unread: [String] = []
    var unreadFiles: [GroupFolder.File] = []
    /// Files the group didn't take after several tries. They're offered again once the rest are in.
    var refused: [GroupFolder.File] = []
    /// What was wrong with the last of them.
    var refusal: String?
    /// Files waiting for a connection, trying again until there is one.
    var waiting: Set<UUID> = []
    /// The doc they go in, once it's there.
    var room: String?
    /// That doc before it's known to be there, under one ID however many tries it takes, Try again included: the group
    /// may have it when the answer was lost.
    var begun: (docID: UUID, payloads: [String])?
    /// Why it's waiting for Try again.
    var problem: String?
    /// Explicit active flag kept true until `addFolderFiles` exits its task group and finishes cleanup.
    var isActive = true
    /// Asked to stop for now. What's on its way finishes, and nothing else starts.
    var isPaused = false
    /// Bringing a doc up to date: each file needs the right to edit it, not to add docs.
    var isUpdate = false
    var source: ReaderPlace?
    var marks: [UUID: GroupFolder.Mark] = [:]

    var done: Int { total - left.count - unread.count - refused.count }
    var isRunning: Bool { problem == nil && isActive }
    var isWaiting: Bool { !waiting.isEmpty }
    /// How far along it all is, from 0 to 1.
    var progress: Double {
        let part = parts.reduce(Double(sent.count)) { $0 + (sent[$1.key] == nil ? $1.value : 0) }
        return min(1, (Double(done) + part) / Double(max(total, 1)))
    }
}

/// One folder in a group's Docs.
struct GroupDocFolder: Identifiable, Equatable {
    let path: [String]
    let count: Int
    var id: [String] { path }
    var name: String { path.last ?? "" }

    /// What's straight inside `path`: the folders in it, by name, and its own docs in order.
    static func contents(of path: [String], in rows: [GroupDocRowItem]) -> (folders: [GroupDocFolder], docs: [GroupDocRowItem]) {
        var counts: [String: Int] = [:], docs: [GroupDocRowItem] = []
        for row in rows where row.preview.folder.starts(with: path) {
            if row.preview.folder.count == path.count { docs.append(row) } else { counts[row.preview.folder[path.count], default: 0] += 1 }
        }
        let folders = counts.map { GroupDocFolder(path: path + [$0.key], count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (folders, docs)
    }
}

extension GroupsModel {
    /// Whether a folder is still going into this group's Docs, which nothing else may interrupt. Says so if it is.
    func isAddingFolder(to group: Group) -> Bool {
        guard let now = folderUploads[group.room], now.isRunning else { return false }
        notice = "\(now.name) is still being added. Try again when it’s done."
        return true
    }

    /// The folder without files that are in the group's Docs already, so adding one again carries on where it stopped.
    func withoutKnown(_ folder: GroupFolder, in group: Group) -> GroupFolder {
        let rows: [GroupDocRowItem]
        if case .ready(let listed) = docsLoadState[group.room] { rows = listed } else { rows = [] }
        struct Place: Hashable { let name: String; let folder: [String] }
        var here = Set(rows.map { Place(name: $0.title, folder: $0.preview.folder) })
        var folder = folder
        let before = folder.files.count
        folder.files.removeAll {
            // As its copy is named.
            let name = $0.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let place = Place(name: name, folder: GroupDocAttachment.shownFolder($0.folder))
            return !here.insert(place).inserted
        }
        folder.known = before - folder.files.count
        return folder
    }

    /// Adds the folder's files in turn. What has already been added stays, whatever happens to the rest.
    func addFolder(_ folder: GroupFolder, to group: Group) {
        guard !closed, !isAddingFolder(to: group), !folder.files.isEmpty else { return }
        #if DEBUG
        if debugDocs { return }
        #endif
        guard docUploadState[group.room] == nil else {
            notice = "Another file is still uploading. Try again when it’s done."
            return
        }
        guard folderUploads[group.room] == nil else {
            notice = "Finish or cancel the previous folder first."
            return
        }
        let folder = withoutKnown(folder, in: group)
        guard !folder.files.isEmpty else { return }
        var upload = GroupFolderUpload(id: folder.id, name: folder.name, total: folder.files.count, left: folder.files, bookmark: folder.bookmark)
        upload.source = folder.source
        // More of a folder that's here already goes in with the rest of it.
        let here = existingFolder(named: folder.name, in: group)
        upload.room = here?.room
        for index in upload.left.indices { upload.left[index].place = (here?.last ?? 0) + Double(index + 1) }
        cancelledFolderIDs.remove(upload.id)
        folderUploads[group.room] = upload
        startFolder(upload.id, in: group)
    }

    /// The doc a folder of this name is, if it's one this person can add to and it follows the group's own access, which is
    /// what they're told new files get.
    private func existingFolder(named name: String, in group: Group) -> (room: String, last: Double)? {
        guard case .ready(let rows) = docsLoadState[group.room], let top = GroupDocAttachment.shownFolder([name]).first,
              let row = rows.first(where: {
                  $0.file != nil && $0.preview.folder.first == top && $0.folderName == name && !$0.restricted && $0.accessLevel >= 50
              }) else { return nil }
        return (row.doc.room, rows.filter { $0.doc.room == row.doc.room }.map(\.place).max() ?? 0)
    }

    func startFolder(_ id: UUID, in group: Group) {
        #if os(iOS)
        beginContinuation(id, group: group)
        #endif
        folderTasks[group.room] = Task {
            defer {
                #if os(iOS)
                endContinuation(id, success: folderUploads[group.room] == nil && !Task.isCancelled)
                #endif
            }
            guard await checkpoint(id, group), isAdding(id, to: group) else { return }
            if snapshotStore != nil {
                do {
                    try await verifyFolder(in: group)
                } catch {
                    guard isAdding(id, to: group) else { return }
                    folderUploads[group.room]?.problem = Self.describe(error)
                    folderUploads[group.room]?.isActive = false
                    return
                }
            }
            guard isAdding(id, to: group) else { return }
            await addFolderFiles(id, to: group)
        }
    }

    /// Lets the files on their way finish, then waits for Resume.
    func pauseFolder(in group: Group) {
        guard folderUploads[group.room]?.isRunning == true else { return }
        #if DEBUG
        if debugDocs {
            folderUploads[group.room]?.isPaused = true
            folderUploads[group.room]?.isActive = false
            folderUploads[group.room]?.problem = "Paused"
            return
        }
        #endif
        folderUploads[group.room]?.isPaused = true
        if let id = folderUploads[group.room]?.id { Task { _ = await checkpoint(id, group) } }
    }

    func retryFolder(in group: Group) {
        guard let now = folderUploads[group.room], !now.isRunning, now.problem != nil || !now.unreadFiles.isEmpty else { return }
        guard docUploadState[group.room] == nil else {
            notice = "Another file is still uploading. Try again when it’s done."
            return
        }
        // Set in one go, so nothing sees it half changed.
        var next = now
        next.left.append(contentsOf: now.unreadFiles)
        next.unreadFiles = []
        next.unread = []
        next.problem = nil
        next.isPaused = false
        next.isActive = true
        folderUploads[group.room] = next
        #if DEBUG
        if debugDocs { return }
        #endif
        startFolder(now.id, in: group)
    }

    /// Stops the files on their way. What's going into the doc right now still gets there.
    func stopFolder(in group: Group) {
        if let current = folderUploads[group.room] {
            cancelledFolderIDs.insert(current.id)
            #if os(iOS)
            endContinuation(current.id, success: false)
            #endif
        }
        folderUploads[group.room] = nil
        folderTasks.removeValue(forKey: group.room)?.cancel()
        Task { await clearCheckpoint(group) }
    }

    /// Totality is being left. Lets what's going into a group get there, for as long as iOS may allow.
    public func leave(within limit: Duration) async {
        isInFront = false
        timesLeft += 1
        let end = ContinuousClock.now + limit
        // Nobody can undo it from outside, so it goes now.
        for room in docRemovals.keys { for index in docRemovals[room]!.indices { docRemovals[room]![index].until = nil } }
        // It starts within a moment.
        let goes = ContinuousClock.now + .milliseconds(docRemovals.isEmpty ? 0 : 300)
        func isBusy() -> Bool {
            if ContinuousClock.now < goes { return true }
            // A room being made for the next doc is work too: cut off, it can take the message store minutes to give up on it.
            return isWorking || folderSteps > 0 || !toppingUpPoolRooms.isEmpty || docUploadState.values.contains { if case .uploading = $0 { true } else { false } }
        }
        while !isInFront, !closed, isBusy(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    public func cameBack() {
        isInFront = true
        putBack(notice)
        // What was being read when Totality was left says it couldn't be, though nothing is wrong with it.
        for (room, state) in docsLoadState {
            switch state {
            case .error: docsToReadAgain.insert(room)
            case .ready(let rows) where rows.contains { $0.problem != nil }: docsToReadAgain.insert(room)
            default: break
            }
        }
        readDocsAgain()
    }

    func readDocsAgain() {
        let rooms = docsToReadAgain
        docsToReadAgain = []
        for group in rooms.compactMap(group) { Task { await loadDocs(in: group) } }
    }

    /// Shows what was said before something went on. That Messages was closed is no news once it's open.
    func putBack(_ said: String?) { notice = said == SharedRoomError.stillOpening.message ? nil : said }

    func waitToBeInFront() async {
        while !isInFront, !closed, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// Whether this is about reaching the server and not about what was sent.
    static func isConnection(_ error: any Error) -> Bool {
        // Anything else, such as a certificate that isn't right, doesn't get better by waiting. A secure connection that
        // couldn't be made does: it's what a connection dropped partway looks like.
        if let error = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                    .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed].contains(error.code)
        }
        if case .unavailable = error as? SharedRoomError { return true }
        return false
    }

    /// How many tries a file gets, and how many may fail one after another before it's the group and not them.
    private static let triesPerFile = 3, refusedInARow = 5
    /// A file that isn't on this phone gets about a quarter of an hour to become reachable.
    private static let mostCopyWaits = 60
    /// How many files are on their way at once. More only share the same connection.
    private static let filesAtOnce = 4

    private enum FolderStep: Sendable {
        case sent(GroupFolder.File, GroupDocAttachment)
        case unread(GroupFolder.File)
        case refused(GroupFolder.File, String)
        /// These are in the group now, or `problem` says why not.
        case listed([UUID], problem: String?)
        case stopped
    }

    /// Several files go up at once. Whatever is up by the time the last batch is in goes in next, so the slow part, putting
    /// them in the group's doc, is done for many files together.
    func addFolderFiles(_ id: UUID, to group: Group) async {
        guard let start = folderUploads[group.room], start.id == id else { return }
        var queue = start.left.filter { start.sent[$0.id] == nil }[...], running = 0, isListing = false, inARow = 0, problem: String?
        await withTaskGroup(of: FolderStep.self) { steps in
            while true {
                if isAdding(id, to: group), problem == nil {
                    while folderUploads[group.room]?.isPaused != true, running < Self.filesAtOnce, let file = queue.popFirst() {
                        running += 1
                        steps.addTask { await self.send(file, for: id, to: group) }
                    }
                    let now = folderUploads[group.room]
                    let ready = (now?.left ?? []).compactMap { file in now?.sent[file.id].map { (file, $0) } }
                    if !isListing, !ready.isEmpty {
                        isListing = true
                        steps.addTask { await self.list(ready, for: id, in: group) }
                    }
                }
                guard let step = await steps.next() else { break }
                if case .listed = step { isListing = false } else { running -= 1 }
                guard isAdding(id, to: group) else { continue }
                switch step {
                case .sent(let file, let attachment):
                    inARow = 0
                    folderUploads[group.room]?.sent[file.id] = attachment
                case .unread(let file):
                    folderUploads[group.room]?.left.removeAll { $0.id == file.id }
                    folderUploads[group.room]?.unread.append(file.name)
                    folderUploads[group.room]?.unreadFiles.append(file)
                case .refused(let file, let why) where file.replaces != nil:
                    folderUploads[group.room]?.left.removeAll { $0.id == file.id }
                    folderUploads[group.room]?.unread.append("\(file.name): \(why)")
                    folderUploads[group.room]?.unreadFiles.append(file)
                case .refused(let file, let why):
                    // It's the file, so the rest go on, unless nothing is getting through.
                    inARow += 1
                    folderUploads[group.room]?.left.removeAll { $0.id == file.id }
                    folderUploads[group.room]?.refused.append(file)
                    folderUploads[group.room]?.refusal = why
                    if inARow >= Self.refusedInARow { problem = why }
                case .listed(let files, let why):
                    let files = Set(files)
                    folderUploads[group.room]?.left.removeAll { files.contains($0.id) }
                    for file in files { folderUploads[group.room]?.sent[file] = nil }
                    if let why { problem = why }
                case .stopped: break
                }
                if !(await checkpoint(id, group)) { problem = "Couldn’t save upload progress." }
                if problem != nil, !isListing { steps.cancelAll() }
            }
        }
        guard isAdding(id, to: group), var now = folderUploads[group.room] else { return }
        now.waiting = []
        now.parts = [:]
        // The refused ones are what Try again is for.
        if problem == nil, !now.refused.isEmpty { problem = now.refusal ?? "Some files couldn’t be added." }
        if let problem {
            now.left = now.refused + now.left
            now.refused = []
            now.problem = problem
        }
        // Nothing left means it finished before the pause took.
        if now.isPaused, now.problem == nil, !now.left.isEmpty { now.problem = "Paused" }
        if now.problem == nil { now.isPaused = false }
        now.isActive = false
        folderUploads[group.room] = now.problem == nil && now.unread.isEmpty ? nil : now
        if folderUploads[group.room] == nil { await clearCheckpoint(group) }
        else { _ = await checkpoint(id, group) }
    }

    /// In the background only the upload with a live continued-processing grant starts another step.
    private func step<T: Sendable>(_ id: UUID, _ work: () async throws -> T) async rethrows -> T {
        while !isInFront, !continuedFolders.contains(id), !closed, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        folderSteps += 1
        defer { folderSteps -= 1 }
        return try await work()
    }

    /// Waits for a connection a little longer each time, and says so. Up to half a minute.
    private func waitForConnection(_ file: UUID, waits: inout Int, for id: UUID, in group: Group) async {
        if isAdding(id, to: group) { folderUploads[group.room]?.waiting.insert(file) }
        try? await Task.sleep(for: folderPause * (1 << min(waits, 4)))
        waits += 1
    }

    private func goOn(_ file: UUID, for id: UUID, in group: Group) {
        if isAdding(id, to: group) { folderUploads[group.room]?.waiting.remove(file) }
    }

    /// Seals one file and puts it on the server. Nothing in the group says so yet.
    private func send(_ file: GroupFolder.File, for id: UUID, to group: Group) async -> FolderStep {
        func isWanted() -> Bool { isAdding(id, to: group) && !Task.isCancelled }
        defer {
            goOn(file.id, for: id, in: group)
            if isAdding(id, to: group) { folderUploads[group.room]?.parts[file.id] = nil }
        }
        var plain: URL?, waits = 0
        // Read before the copy, so a change while it's sent is seen next time.
        var stamp: String?
        if let item = file.item, let source = readerAttachments { stamp = try? await source.stamps(of: [item])[item.id] }
        if let replaces = file.replaces {
            guard let live = self.group(group.room), let room = folderUploads[group.room]?.room,
                  let doc = live.docs.first(where: { $0.room == room }) else { return .stopped }
            if let refusal = await refusesReplacing(replaces.place, in: doc, expected: replaces.expected, group: live) {
                return .refused(file, Self.words(refusal))
            }
        }
        while plain == nil {
            guard isWanted() else { return .stopped }
            let left = timesLeft
            do {
                plain = try await step(id) { try await file.copy() }
            } catch {
                guard isWanted() else { return .stopped }
                // Being left partway says nothing about the file.
                if left != timesLeft { continue }
                // One that's gone, changed or can't be copied doesn't hold up the others. One in Google Drive or iCloud may
                // only be out of reach just now.
                guard Self.isConnection(error) || (error as? CocoaError)?.code == .ubiquitousFileUnavailable, waits < Self.mostCopyWaits else {
                    return .unread(file)
                }
                await waitForConnection(file.id, waits: &waits, for: id, in: group)
            }
        }
        goOn(file.id, for: id, in: group)
        guard let copy = plain else { return .stopped }
        if let stamp {
            let hash = await Self.contentHash(of: copy)
            if isAdding(id, to: group) { folderUploads[group.room]?.marks[file.id] = .init(stamp: stamp, hash: hash) }
        }
        do {
            let draft = try await seal(copy, for: id)
            defer { draft.cleanup() }
            let locations = try await GroupDocAttachmentCrypto.send(draft.sealedFile) { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.isAdding(id, to: group), self.folderUploads[group.room]?.left.contains(where: { $0.id == file.id }) == true else { return }
                    self.folderUploads[group.room]?.parts[file.id] = min(max(fraction, 0), 1)
                }
            } piece: { try await self.sendFolderPiece($0, of: file.id, for: id, in: group, progress: $1) }
            return .sent(file, draft.attachment(locations: locations, folder: file.folder, inFolderDoc: true))
        } catch {
            return isWanted() ? .refused(file, Self.describe(error)) : .stopped
        }
    }

    /// The plain copy goes as soon as it's sealed.
    private func seal(_ copy: URL, for id: UUID) async throws -> GroupDocAttachmentCrypto.SealedDraft {
        defer { ReaderCopies.remove(copy) }
        let name = copy.lastPathComponent
        return try await step(id) { try await Task.detached(priority: .userInitiated) { try GroupDocAttachmentCrypto.sealFile(copy, filename: name) }.value }
    }

    /// One piece of a sealed file, tried until there's a connection. Anything else wrong with it gets a few tries.
    private func sendFolderPiece(
        _ piece: URL, of file: UUID, for id: UUID, in group: Group, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        var waits = 0, failures = 0
        while true {
            guard isAdding(id, to: group) else { throw CancellationError() }
            try Task.checkCancellation()
            let left = timesLeft
            do {
                let location = try await step(id) { try await rooms.uploadEncryptedBlob(piece, progress: progress) }
                goOn(file, for: id, in: group)
                return location
            } catch {
                guard isAdding(id, to: group) else { throw CancellationError() }
                try Task.checkCancellation()
                if left != timesLeft { continue }
                if Self.isConnection(error) {
                    await waitForConnection(file, waits: &waits, for: id, in: group)
                    continue
                }
                goOn(file, for: id, in: group)
                failures += 1
                guard failures < Self.triesPerFile else { throw error }
                try? await Task.sleep(for: folderPause * (1 << (failures - 1)))
            }
        }
    }

    /// Points each place at its new file, one post each. One that isn't taken is named and the rest go on.
    private func replace(_ ready: [(GroupFolder.File, GroupDocAttachment)], for id: UUID, in group: Group) async -> FolderStep {
        guard let upload = folderUploads[group.room], upload.id == id, let live = self.group(group.room),
              let doc = live.docs.first(where: { $0.room == upload.room }) else {
            return .listed([], problem: "This couldn’t be found in the group. Try again.")
        }
        var taken: [(GroupFolder.File, GroupDocAttachment)] = [], settled: [UUID] = []
        for (file, attachment) in ready {
            guard isAdding(id, to: group), let replaces = file.replaces else { break }
            let result = await step(id) {
                await point(attachment, at: replaces.place, in: doc, expected: replaces.expected, group: live)
            }
            settled.append(file.id)
            if case .replaced = result {
                taken.append((file, attachment))
            } else if folderUploads[group.room]?.id == id {
                folderUploads[group.room]?.unread.append("\(file.name): \(Self.words(result))")
                folderUploads[group.room]?.unreadFiles.append(file)
            }
        }
        if let room = upload.room { await recordOrigins(taken, room: room, for: id, in: group) }
        return .listed(settled, problem: nil)
    }

    /// Puts files that are on the server in the group's doc for the folder, which is made for the first of them.
    private func list(_ ready: [(GroupFolder.File, GroupDocAttachment)], for id: UUID, in group: Group) async -> FolderStep {
        guard let upload = folderUploads[group.room], upload.id == id else { return .listed([], problem: nil) }
        let replacing = ready.filter { $0.0.replaces != nil }
        if !replacing.isEmpty { return await replace(replacing, for: id, in: group) }
        // On its own, so Stop doesn't leave a doc half made.
        return await Task { [self] in
            let files = ready.map(\.0.id), attachments = ready.map(\.1), places = ready.map(\.0.place)
            var failures = 0, waits = 0
            func nothing(_ why: String?) -> FolderStep { .listed([], problem: why) }
            guard let host = docHosts[.reader] else { return nothing("Reader isn’t ready right now.") }
            let name = upload.name
            var room = upload.room
            var initial = upload.begun
            /// Goes on in a new doc, once it's sure the one it was going in is gone.
            @MainActor func startOver() {
                room = nil
                initial = nil
                if folderUploads[group.room]?.id == id {
                    folderUploads[group.room]?.room = nil
                    folderUploads[group.room]?.begun = nil
                }
            }
            /// Which of these the doc has. A doc that takes several posts can be made with only the first of them there.
            @MainActor func missing(from known: String) async throws -> Set<UUID> {
                guard let live = self.group(group.room), let doc = live.docs.first(where: { $0.room == known }) else { return Set(attachments.map(\.id)) }
                let state = try await readDoc(doc, in: live)
                return Set(attachments.map(\.id)).subtracting((host.files(room: known, replay: state.replay) ?? []).map(\.id))
            }
            @MainActor func isListed() -> Bool {
                guard let room, case .ready(let rows) = docsLoadState[group.room] else { return false }
                return Set(rows.filter { $0.doc.room == room }.compactMap(\.file)).isSuperset(of: attachments.map(\.id))
            }
            while !closed {
                // Stopped between two tries. What's under way is finished, and nothing new begins.
                guard isAdding(id, to: group) else { return nothing(nil) }
                let left = timesLeft, said = notice
                var why: String?, isOffline = false
                if let known = room, let live = self.group(group.room), let doc = live.docs.first(where: { $0.room == known && !$0.pool }), let docID = doc.docID {
                    do {
                        try await step(id) {
                            // Made partway earlier. It's finished before anything else goes in.
                            if pendingIncompleteDocs[known] != nil, await retryIncompleteDoc(doc, in: live) == nil {
                                throw SharedRoomError.failed(notice ?? "The files couldn’t be added.")
                            }
                            for post in try host.payloads(adding: attachments, places: places, to: docID) { try await postDocMutation(post, in: doc, group: live) }
                            await loadChangedDocs(added: known, in: live)
                        }
                        await recordOrigins(ready, room: known, for: id, in: group)
                        return .listed(files, problem: nil)
                    } catch {
                        if case .notAllowed = error as? SharedRoomError, let state = try? await readDoc(doc, in: live), state.isClosed {
                            guard isAdding(id, to: group) else { return nothing(nil) }
                            startOver()
                            continue
                        }
                        why = Self.describe(error)
                        isOffline = Self.isConnection(error)
                        // An answer that was lost may have been a yes.
                        if case .deliveryUnknown = error as? SharedRoomError { isOffline = true }
                    }
                } else if let known = room {
                    // Taken out of the group, or what this phone last read of the group is old.
                    do {
                        if try await isGone(known, from: group) {
                            startOver()
                            continue
                        }
                        why = "This folder couldn’t be found in the group. Try again."
                        _ = await refresh(checking: nil)
                    } catch {
                        why = Self.describe(error)
                        isOffline = Self.isConnection(error)
                    }
                } else {
                    guard await hasRoomForFile(id, in: group) else {
                        if left != timesLeft, isAdding(id, to: group) { continue }
                        return nothing(isAdding(id, to: group) ? Self.poolEmptyMessage : nil)
                    }
                    do {
                        let isAnotherTry = initial != nil
                        let new = try initial ?? host.initialPayloads(folder: name, files: attachments, places: places)
                        initial = new
                        if folderUploads[group.room]?.id == id { folderUploads[group.room]?.begun = new }
                        guard await checkpoint(id, group), isAdding(id, to: group) else { return nothing("Couldn’t save upload progress.") }
                        let made = await step(id) { await makeFileDoc(new.docID, payloads: new.payloads, left: left, isAnotherTry: isAnotherTry, in: group) }
                        // One that's there but not finished has its row, with Try again.
                        room = made ?? self.group(group.room)?.docs.first { $0.docID == new.docID }?.room
                        if folderUploads[group.room]?.id == id { folderUploads[group.room]?.room = room }
                        if let made, try await !missing(from: made).isEmpty {
                            // The rest go the way more files would.
                            failures += 1
                            guard failures < Self.triesPerFile else { return nothing("The files couldn’t be added.") }
                            continue
                        }
                        if made != nil {
                            await loadChangedDocs(added: made, in: self.group(group.room) ?? group)
                            scheduleOwnedDocPoolTopUps()
                            await recordOrigins(ready, room: made!, for: id, in: group)
                            return .listed(files, problem: nil)
                        }
                        if room != nil { await loadDocs(in: group) }
                        if isListed(), let room {
                            await recordOrigins(ready, room: room, for: id, in: group)
                            return .listed(files, problem: nil)
                        }
                        why = notice
                    } catch {
                        why = Self.describe(error)
                    }
                }
                putBack(said)
                if left != timesLeft { continue }
                if isOffline, waits < Self.mostCopyWaits {
                    guard isAdding(id, to: group) else { return nothing(nil) }
                    await waitForConnection(id, waits: &waits, for: id, in: group)
                    goOn(id, for: id, in: group)
                    continue
                }
                // Another change in the group can get in the way.
                failures += 1
                guard failures < Self.triesPerFile else { return nothing(why ?? "The files couldn’t be added.") }
                try? await Task.sleep(for: folderPause * (1 << (failures - 1)))
            }
            return .stopped
        }.value
    }

    /// Whether the group says a doc isn't in it any more, asked afresh.
    private func isGone(_ doc: String, from group: Group) async throws -> Bool {
        guard let live = readGroup(try await rooms.publicationHistory(of: group.room), room: group.room), !live.listingIncomplete else { return false }
        return !live.docs.contains { $0.room == doc && !$0.pool }
    }

    /// A phone that locks itself stops the folder, so it stays on until that's done.
    static func staysAwake(_ on: Bool) {
        #if os(iOS)
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
        #endif
    }

    private func isAdding(_ id: UUID, to group: Group) -> Bool { !closed && folderUploads[group.room]?.id == id }

    /// Waits for the group to have a room for one more file. The owner's phone makes them, two at a time.
    private func hasRoomForFile(_ id: UUID, in group: Group) async -> Bool {
        for wait in 0..<20 {
            guard isAdding(id, to: group) else { return false }
            let live = self.group(group.room) ?? group
            if !isWorking {
                if hasAvailablePoolRoom(in: live) { return true }
                ensureDocPoolTopUp(in: live)
                await poolTopUpTask?.value
                if hasAvailablePoolRoom(in: self.group(group.room) ?? live) { continue }
                if wait > 0 { _ = await refresh(checking: nil) }
            }
            try? await Task.sleep(for: folderPause)
        }
        return false
    }
}

/// Only stable source identities survive termination. Never persist a temporary plaintext copy.
struct FolderCheckpoint: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let id: UUID
        let item: ReaderAttachment?
        let name: String
        let folder: [String]
        let place: Double
        var replaces: GroupFolder.Replaces?
    }
    var isUpdate: Bool?
    var source: ReaderPlace?
    var marks: [UUID: GroupFolder.Mark]?
    let id: UUID
    let name: String
    let total: Int
    let remaining: [Entry]
    let sent: [UUID: GroupDocAttachment]
    let bookmark: Data?
    let room: String?
    let docID: UUID?
    let payloads: [String]?
    let paused: Bool
    let unread: [String]
    let unreadIDs: Set<UUID>
    let problem: String?

    init(_ upload: GroupFolderUpload) {
        id = upload.id
        name = upload.name
        total = upload.total
        unreadIDs = Set(upload.unreadFiles.map(\.id))
        remaining = (upload.refused + upload.left + upload.unreadFiles).map {
            Entry(id: $0.id, item: $0.item, name: $0.name, folder: $0.folder, place: $0.place, replaces: $0.replaces)
        }
        isUpdate = upload.isUpdate
        source = upload.source
        marks = upload.marks
        sent = upload.sent
        bookmark = upload.bookmark
        room = upload.room
        docID = upload.begun?.docID
        payloads = upload.begun?.payloads
        paused = upload.isPaused
        unread = upload.unread
        problem = upload.problem
    }

    func restore(source: (any ReaderAttachmentSource)?) throws -> GroupFolderUpload {
        var stale = false
        let root = try bookmark.map {
            try URL(resolvingBookmarkData: $0, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        let access = root.map(FolderAccess.init)
        let files = remaining.map { entry in
            GroupFolder.File(id: entry.id, item: entry.item, place: entry.place, replaces: entry.replaces, name: entry.name, folder: entry.folder) {
                if let item = entry.item, let source { return try await source.copy(item) }
                let path = entry.folder.dropFirst() + [entry.name]
                guard let root, let access, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") })
                else { throw ReaderAttachmentError.changed }
                let file = path.reduce(root) { $0.appendingPathComponent($1) }
                return try await access.copy(file, inside: entry.folder.dropFirst())
            }
        }
        var upload = GroupFolderUpload(id: id, name: name, total: total, left: files.filter { !unreadIDs.contains($0.id) }, bookmark: bookmark, sent: sent,
                                       unread: unread, room: room, problem: paused ? "Paused" : problem,
                                       isActive: false, isPaused: paused)
        upload.isUpdate = isUpdate ?? false
        upload.source = self.source
        upload.marks = marks ?? [:]
        upload.unreadFiles = files.filter { unreadIDs.contains($0.id) }
        if let docID, let payloads { upload.begun = (docID, payloads) }
        return upload
    }
}

extension GroupsModel {
    func checkpoint(_ id: UUID, _ group: Group) async -> Bool {
        #if DEBUG
        if debugDocs { return true }
        #endif
        guard !closed, let upload = folderUploads[group.room], upload.id == id else { return false }
        folderContinuations[id]?.report(upload)
        guard let snapshotStore else { return true }
        do {
            try await snapshotStore.saveFolder(upload, room: group.room)
            return true
        } catch {
            if folderUploads[group.room]?.id == id {
                folderUploads[group.room]?.problem = "Couldn’t save upload progress."
            }
            return false
        }
    }

    func clearCheckpoint(_ group: Group) async {
        guard folderUploads[group.room] == nil else { return }
        #if DEBUG
        if debugDocs { return }
        #endif
        await snapshotStore?.remove(key: "groups.folder." + group.room)
    }

    func verifyFolder(in group: Group, restoring: GroupFolderUpload? = nil) async throws {
        let history = try await rooms.historyForAccessCheck(of: group.room)
        guard let live = readGroup(history, room: group.room), !live.listingIncomplete,
              let upload = restoring ?? folderUploads[group.room], upload.isUpdate || canCreateDocs(in: live) else { throw SharedRoomError.notAllowed }
        if let room = upload.room ?? live.docs.first(where: { upload.begun != nil && $0.docID == upload.begun?.docID })?.room {
            guard let doc = live.docs.first(where: { $0.room == room && (upload.isUpdate || !$0.restricted) && !$0.pool }),
                  let own = ownUsername else { throw SharedRoomError.notAllowed }
            let state = try await readDoc(doc, in: live)
            guard !state.isClosed, state.replay.sanitizedHistory.members.contains(where: {
                !$0.isInvited && $0.level >= 50 && $0.username.lowercased() == own.lowercased()
            }) else { throw SharedRoomError.notAllowed }
            if restoring != nil { return }
            guard folderUploads[group.room]?.id == upload.id else { throw CancellationError() }
            if !state.isComplete {
                guard let begun = upload.begun, begun.docID == doc.docID else { throw SharedRoomError.notAllowed }
                pendingIncompleteDocs[room] = PendingIncompleteDoc(room: room, groupRoom: group.room, kind: .reader,
                    docID: begun.docID, restricted: false, grants: nil, payloads: { _ in begun.payloads }, creator: own)
            }
            folderUploads[group.room]?.room = room
            let host = docHosts[.reader]
            let listed = await Task.detached {
                let files = host?.files(room: room, replay: state.replay) ?? []
                let known = Set(files.map(\.id))
                let paths = Set(files.map { GroupDocAttachment.shownFolder($0.attachment.folder) + [$0.attachment.filename] })
                return Set(upload.left.compactMap { file -> UUID? in
                    // One that replaces shares its name with what it replaces; posting it again is harmless.
                    if file.replaces != nil { return nil }
                    if let sent = upload.sent[file.id], known.contains(sent.id) { return file.id }
                    let name = file.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                    return paths.contains(GroupDocAttachment.shownFolder(file.folder) + [name]) ? file.id : nil
                })
            }.value
            guard folderUploads[group.room]?.id == upload.id else { throw CancellationError() }
            folderUploads[group.room]?.left.removeAll { listed.contains($0.id) }
            for file in listed { folderUploads[group.room]?.sent[file] = nil }
        }
    }

    func restoreFolder(in group: Group) async {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard folderUploads[group.room] == nil, let snapshotStore, docHosts[.reader] != nil,
              let saved = await snapshotStore.load(FolderCheckpoint.self, key: "groups.folder." + group.room),
              saved.isUpdate == true || canCreateDocs(in: group),
              !closed, folderUploads[group.room] == nil else { return }
        do {
            let source = readerAttachments
            guard source != nil || saved.bookmark != nil || saved.remaining.isEmpty else { return }
            let upload = try await Task.detached { try saved.restore(source: source) }.value
            guard !closed, folderUploads[group.room] == nil else { return }
            try await verifyFolder(in: group, restoring: upload)
            guard !closed, folderUploads[group.room] == nil, !cancelledFolderIDs.contains(upload.id) else { return }
            folderUploads[group.room] = upload
            guard folderUploads[group.room]?.id == upload.id, !closed, upload.problem == nil else { return }
            folderUploads[group.room]?.isActive = true
            startFolder(upload.id, in: group)
        } catch { notice = "Couldn’t resume the folder. Check access and reopen Docs." }
    }
}

private extension SavedSnapshotStore {
    func saveFolder(_ upload: GroupFolderUpload, room: String) throws {
        try save(FolderCheckpoint(upload), key: "groups.folder." + room, whileLocked: true)
    }
}
