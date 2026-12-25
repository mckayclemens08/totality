import Foundation
import TotalityCore

/// A folder someone chose for a group's Docs, from the Reader, a linked Google Drive or this iPhone's files.
struct GroupFolder: Identifiable, Sendable {
    struct File: Sendable {
        let name: String
        /// The folders it's in, the chosen one first.
        let folder: [String]
        /// Makes a plain copy in `ReaderCopies` for the upload to seal. Whoever asked removes it.
        let copy: @MainActor @Sendable () async throws -> URL
    }

    enum Problem: Error { case empty, tooMany }

    /// Each file is a doc with an encrypted room of its own, so a folder has a limit.
    static let most = 50
    private static let mostFolders = 100

    let id = UUID()
    let name: String
    var files: [File]
    /// Files left out because they're in the group's Docs already.
    var known = 0

    /// Everything in a folder of the Reader or Google Drive, folders inside it included.
    static func reading(_ place: ReaderPlace, from source: any ReaderAttachmentSource) async throws -> GroupFolder {
        var files: [File] = [], left = [(place, [place.title])], seen = Set<String>()
        while !left.isEmpty {
            try Task.checkCancellation()
            let (place, path) = left.removeFirst()
            // A folder in Google Drive can hold itself.
            guard seen.insert(place.origin ?? place.id.uuidString).inserted else { continue }
            guard seen.count <= mostFolders else { throw Problem.tooMany }
            let page = try await source.page(in: place)
            files += page.files.map { item in File(name: item.filename, folder: path) { try await source.copy(item) } }
            guard files.count <= most else { throw Problem.tooMany }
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
            File(name: file.lastPathComponent, folder: folder) { try await access.copy(file) }
        }
        return GroupFolder(name: url.lastPathComponent, files: files)
    }

    private static func contents(of url: URL) throws -> [(URL, [String])] {
        var files: [(URL, [String])] = [], left = [(url, [url.lastPathComponent])], folders = 0
        while !left.isEmpty {
            let (folder, path) = left.removeFirst()
            folders += 1
            guard folders <= mostFolders else { throw Problem.tooMany }
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
            let inside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for file in inside {
                // Neither for a link, so nothing outside the folder is ever read.
                let kind = try file.resourceValues(forKeys: Set(keys))
                if kind.isRegularFile == true { files.append((file, path)) }
                if kind.isDirectory == true, kind.isPackage != true { left.append((file, path + [file.lastPathComponent])) }
            }
            guard files.count <= most else { throw Problem.tooMany }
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
    func copy(_ file: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) { [self] in
            try withExtendedLifetime(self) {
                let place = try ReaderCopies.place(named: file.lastPathComponent)
                var refused: NSError?, result: Result<Void, any Error> = .success(())
                NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &refused) { found in
                    result = Result { try FileManager.default.copyItem(at: found, to: place) }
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
    /// Why it's waiting for Try again.
    var problem: String?

    var done: Int { total - left.count - unread.count }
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
        let here = Set(rows.map { Place(name: $0.title, folder: $0.preview.folder) })
        var folder = folder
        let before = folder.files.count
        folder.files.removeAll {
            // As its copy is named.
            let name = $0.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            return here.contains(Place(name: name, folder: GroupDocAttachment.shownFolder($0.folder)))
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
        folderUploads[group.room]?.problem = nil
        Task { await addFolderFiles(now.id, to: group) }
    }

    /// Stops after the file that's being added, or before it if it hasn't reached the group.
    func stopFolder(in group: Group) {
        let wasRunning = folderUploads[group.room]?.isRunning == true
        folderUploads[group.room] = nil
        if wasRunning { cancelUpload(in: group) }
    }

    func addFolderFiles(_ id: UUID, to group: Group) async {
        var failures = 0
        while !closed, let now = folderUploads[group.room], now.id == id, now.problem == nil, let file = now.left.first {
            guard await hasRoomForFile(id, in: group) else {
                if isAdding(id, to: group) { folderUploads[group.room]?.problem = Self.poolEmptyMessage }
                return
            }
            let copy: URL
            do {
                copy = try await file.copy()
            } catch {
                guard isAdding(id, to: group) else { return }
                // One that's gone, changed or can't be copied doesn't hold up the others.
                folderUploads[group.room]?.left.removeFirst()
                folderUploads[group.room]?.unread.append(file.name)
                continue
            }
            guard isAdding(id, to: group) else { return ReaderCopies.remove(copy) }
            let earlier = Set(pendingIncompleteDocs.keys), said = notice
            let task = Task { @MainActor [weak self] in await self?.uploadFile(copy, folder: file.folder, in: group) }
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
            let isListed = room != nil || !Set(pendingIncompleteDocs.keys).subtracting(earlier).isEmpty
            if !isListed {
                // Another change in the group can get in the way once or twice. After that it's something to look at.
                failures += 1
                guard failures < 3 else {
                    folderUploads[group.room]?.problem = problem ?? notice ?? "\(file.name) couldn’t be added."
                    notice = said
                    return
                }
                notice = said
                try? await Task.sleep(for: folderPause)
                continue
            }
            failures = 0
            folderUploads[group.room]?.left.removeFirst()
        }
        guard isAdding(id, to: group), let now = folderUploads[group.room], now.problem == nil else { return }
        if now.unread.isEmpty { folderUploads[group.room] = nil }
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
