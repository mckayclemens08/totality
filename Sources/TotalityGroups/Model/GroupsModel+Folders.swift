import Foundation
import TotalityCore
#if canImport(UIKit)
import UIKit
#endif

/// A folder someone chose for a group's Docs, from the Reader, a linked Google Drive or this iPhone's files.
struct GroupFolder: Identifiable, Sendable {
    struct File: Sendable {
        let name: String
        /// The folders it's in, the chosen one first.
        let folder: [String]
        /// Makes a plain copy in `ReaderCopies` for the upload to seal. Whoever asked removes it.
        let copy: @MainActor @Sendable () async throws -> URL
    }

    enum Problem: Error { case empty }

    let id = UUID()
    let name: String
    var files: [File]
    /// Files left out because one of the same name is in that folder of the group's Docs already.
    var known = 0

    /// Everything in a folder of the Reader or Google Drive, folders inside it included.
    static func reading(_ place: ReaderPlace, from source: any ReaderAttachmentSource) async throws -> GroupFolder {
        var files: [File] = [], left = [(place, [place.title])], seen = Set<String>(), taken = Set<UUID>()
        while !left.isEmpty {
            try Task.checkCancellation()
            let (place, path) = left.removeFirst()
            // A folder in Google Drive can hold itself.
            guard seen.insert(place.origin ?? place.id.uuidString).inserted else { continue }
            let page = try await source.wholePage(in: place)
            // One file in Google Drive can be in two places.
            files += page.files.filter { taken.insert($0.id).inserted }.map { item in
                File(name: item.filename, folder: path) { try await source.copy(item) }
            }
            left += page.folders.map { ($0, path + [$0.title]) }
        }
        guard !files.isEmpty else { throw Problem.empty }
        return GroupFolder(name: place.title, files: files)
    }

    /// Everything in a folder of this iPhone's files. It stays open to read for as long as any of its files is wanted.
    static func reading(_ url: URL) async throws -> GroupFolder {
        let access = FolderAccess(url)
        let found = try await Task.detached(priority: .userInitiated) { try Self.contents(of: url) }.value
        let files = found.map { file, folder in
            File(name: file.lastPathComponent, folder: folder) { try await access.copy(file, inside: folder.dropFirst()) }
        }
        return GroupFolder(name: url.lastPathComponent, files: files)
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

/// A folder on its way into a group's Docs, one file at a time.
struct GroupFolderUpload: Identifiable, Sendable {
    let id: UUID
    let name: String
    let total: Int
    var left: [GroupFolder.File]
    /// Files that couldn't be read where they are, by name.
    var unread: [String] = []
    /// Files the group didn't take after several tries. They're offered again once the rest are in.
    var refused: [GroupFolder.File] = []
    /// What was wrong with the last of them.
    var refusal: String?
    /// There's no connection, so it's trying again until there is.
    var isWaiting = false
    /// Why it's waiting for Try again.
    var problem: String?

    var done: Int { total - left.count - unread.count - refused.count }
    var isRunning: Bool { problem == nil && !left.isEmpty }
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
        guard case .ready(let rows) = docsLoadState[group.room] else { return folder }
        struct Place: Hashable { let name: String; let folder: [String] }
        var here = Dictionary(rows.map { (Place(name: $0.title, folder: $0.preview.folder), 1) }, uniquingKeysWith: +)
        var folder = folder
        let before = folder.files.count
        folder.files.removeAll {
            // As its copy is named.
            let name = $0.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let place = Place(name: name, folder: GroupDocAttachment.shownFolder($0.folder))
            guard let left = here[place], left > 0 else { return false }
            here[place] = left - 1
            return true
        }
        folder.known = before - folder.files.count
        return folder
    }

    /// Adds the folder's files in turn. What has already been added stays, whatever happens to the rest.
    func addFolder(_ folder: GroupFolder, to group: Group) {
        guard !closed, !isAddingFolder(to: group), !folder.files.isEmpty else { return }
        guard docUploadState[group.room] == nil else {
            notice = "Another file is still uploading. Try again when it’s done."
            return
        }
        let upload = GroupFolderUpload(id: folder.id, name: folder.name, total: folder.files.count, left: folder.files)
        folderUploads[group.room] = upload
        Task { await addFolderFiles(upload.id, to: group) }
    }

    func retryFolder(in group: Group) {
        guard let now = folderUploads[group.room], now.problem != nil else { return }
        guard docUploadState[group.room] == nil else {
            notice = "Another file is still uploading. Try again when it’s done."
            return
        }
        folderUploads[group.room]?.problem = nil
        Task { await addFolderFiles(now.id, to: group) }
    }

    /// Stops after the file that's being added, or before it if it hasn't reached the group.
    func stopFolder(in group: Group) {
        let wasRunning = folderUploads[group.room]?.isRunning == true
        folderUploads[group.room] = nil
        if wasRunning { cancelUpload(in: group) }
    }

    /// Totality is being left. Lets what's going into a group get there, for as long as iOS may allow.
    public func leave(within limit: Duration) async {
        isInFront = false
        timesLeft += 1
        let end = ContinuousClock.now + limit
        func isBusy() -> Bool {
            isWorking || docUploadState.values.contains { if case .uploading = $0 { true } else { false } }
        }
        while !isInFront, !closed, isBusy(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    public func cameBack() {
        isInFront = true
        // A doc that was being read when Totality was left says it couldn't be, though nothing is wrong with it.
        for (room, state) in docsLoadState {
            guard case .ready(let rows) = state, rows.contains(where: { $0.problem != nil }), let group = group(room) else { continue }
            Task { await loadDocs(in: group) }
        }
    }

    func waitToBeInFront() async {
        while !isInFront, !closed, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// Whether this is about reaching the server and not about what was sent.
    static func isConnection(_ error: any Error) -> Bool {
        if let error = error as? URLError { return ![.cancelled, .badURL, .unsupportedURL, .fileDoesNotExist].contains(error.code) }
        if case .unavailable = error as? SharedRoomError { return true }
        return false
    }

    /// How many tries a file gets, and how many may fail one after another before it's the group and not them.
    private static let triesPerFile = 3, refusedInARow = 5
    /// A file that isn't on this phone gets about a quarter of an hour to become reachable.
    private static let mostCopyWaits = 60

    func addFolderFiles(_ id: UUID, to group: Group) async {
        var failures = 0, waits = 0, inARow = 0
        while !closed, let now = folderUploads[group.room], now.id == id, now.problem == nil, let file = now.left.first {
            await waitToBeInFront()
            let left = timesLeft
            guard await hasRoomForFile(id, in: group) else {
                if isAdding(id, to: group), left != timesLeft { continue }
                if isAdding(id, to: group) { folderUploads[group.room]?.problem = Self.poolEmptyMessage }
                return
            }
            let copy: URL
            do {
                copy = try await file.copy()
            } catch {
                guard isAdding(id, to: group) else { return }
                // It's in Google Drive or iCloud, and there's no way to it just now.
                if Self.isConnection(error) || (error as? CocoaError)?.code == .ubiquitousFileUnavailable, waits < Self.mostCopyWaits {
                    folderUploads[group.room]?.isWaiting = true
                    try? await Task.sleep(for: folderPause * (1 << min(waits, 4)))
                    waits += 1
                    continue
                }
                waits = 0
                folderUploads[group.room]?.isWaiting = false
                // One that's gone, changed or can't be copied doesn't hold up the others.
                folderUploads[group.room]?.left.removeFirst()
                folderUploads[group.room]?.unread.append(file.name)
                failures = 0
                if offerRefused(in: group, inARow: inARow) { return }
                continue
            }
            guard isAdding(id, to: group) else { return ReaderCopies.remove(copy) }
            let earlier = unfinished(in: group), said = notice
            // As it is now: the rooms it had when this began have been used.
            let live = self.group(group.room) ?? group
            let task = Task { @MainActor [weak self] in await self?.uploadFile(copy, folder: file.folder, in: live) }
            docUploadTasks[group.room] = task
            let room = await task.value
            ReaderCopies.remove(copy)
            var problem: String?
            if case .failed(_, _, _, _, let error) = docUploadState[group.room] {
                docUploadState[group.room] = nil
                problem = error
            }
            guard isAdding(id, to: group) else { return }
            // One that reached the group but isn't finished has a row of its own, with Try again.
            let partway = room == nil ? unfinished(in: group).subtracting(earlier) : []
            let isListed = room != nil || !partway.isEmpty
            if !partway.isEmpty, await finish(partway, id, in: group) { notice = said }
            guard isAdding(id, to: group) else { return }
            let why = problem ?? notice ?? "\(file.name) couldn’t be added."
            if !isListed {
                notice = said
                // Totality was left partway, which says nothing about the file.
                if left != timesLeft { continue }
                if uploadLostConnection {
                    folderUploads[group.room]?.isWaiting = true
                    try? await Task.sleep(for: folderPause * (1 << min(waits, 4)))
                    waits += 1
                    continue
                }
                // Another change in the group can get in the way. After a few tries it's the file, so the rest go on.
                failures += 1
                if failures < Self.triesPerFile {
                    try? await Task.sleep(for: folderPause * (1 << (failures - 1)))
                    continue
                }
                folderUploads[group.room]?.refused.append(file)
                folderUploads[group.room]?.refusal = why
                inARow += 1
            } else {
                inARow = 0
            }
            failures = 0
            waits = 0
            folderUploads[group.room]?.isWaiting = false
            folderUploads[group.room]?.left.removeFirst()
            if offerRefused(in: group, inARow: inARow) { return }
        }
        guard isAdding(id, to: group), let now = folderUploads[group.room], now.problem == nil else { return }
        if now.unread.isEmpty { folderUploads[group.room] = nil }
    }

    /// Once the others are in, or when nothing is getting through, the refused ones are what Try again is for.
    private func offerRefused(in group: Group, inARow: Int) -> Bool {
        guard let now = folderUploads[group.room], !now.refused.isEmpty, now.left.isEmpty || inARow >= Self.refusedInARow else { return false }
        folderUploads[group.room]?.left = now.refused + now.left
        folderUploads[group.room]?.refused = []
        folderUploads[group.room]?.problem = now.refusal ?? "Some files couldn’t be added."
        return true
    }

    /// Being left or losing the connection can stop a file once it has its row. It's all on the server by then, so the
    /// rest is a few short steps. False leaves the row with its Try again.
    private func finish(_ docs: Set<String>, _ id: UUID, in group: Group) async -> Bool {
        for attempt in 0..<Self.triesPerFile {
            try? await Task.sleep(for: folderPause * (1 << attempt))
            await waitToBeInFront()
            for room in docs where pendingIncompleteDocs[room] != nil {
                guard isAdding(id, to: group), let live = self.group(group.room),
                      let doc = live.docs.first(where: { $0.room == room }) else { continue }
                await retryIncompleteDoc(doc, in: live)
            }
            if docs.isDisjoint(with: unfinished(in: group)) { return true }
            guard isAdding(id, to: group) else { return false }
        }
        return false
    }

    /// Docs that reached this group without all that's in them.
    private func unfinished(in group: Group) -> Set<String> {
        Set(pendingIncompleteDocs.filter { $0.value.groupRoom == group.room }.keys)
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
