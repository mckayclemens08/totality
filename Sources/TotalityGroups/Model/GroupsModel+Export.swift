import Foundation
import TotalityCore

/// What a decrypted export can include, counted before it starts.
public struct GroupExportScope: Equatable, Sendable {
    public var docs: [GroupDoc]
    public var channels: [GroupChannel]
}

/// Why an export stopped.
public enum GroupExportError: Error, Equatable, LocalizedError {
    case notAllowed
    case nothingReadable
    case notEnoughSpace(neededMB: Int)
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "This export is over 4 GB. Export documents and chat separately."
        case .notAllowed: "Only owners and admins can export a group."
        case .nothingReadable: "There are no readable documents or messages yet."
        case .notEnoughSpace(let mb): "Not enough space. Free up \(mb) MB and try again."
        }
    }
}

/// A finished export, waiting to be saved. The file isn't encrypted.
public struct GroupExportFile: Equatable, Sendable {
    public let url: URL
    public let byteCount: Int64
    /// What couldn't be read in full, such as "#general" or "Print guide: Cover.pdf". Also listed in the zip.
    public var missing: [String] = []
}

extension GroupsModel {
    /// Where unsaved exports wait. Cleared when an export is saved, cancelled or left, and at the next export.
    static var exportsDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("GroupExports", isDirectory: true)
    }

    /// The most messages an export reads from one channel.
    static let exportMessageLimit = 200_000

    /// Deletes every unsaved export on this phone.
    public static func removeUnsavedExports() {
        try? FileManager.default.removeItem(at: exportsDirectory)
    }

    /// Owners and admins may export what they can read.
    public func canExport(_ group: Group) -> Bool {
        ownRole(in: group)?.manages == true
    }

    /// The docs and text channels an export could include. Docs this account can't open are left out later.
    public func exportScope(of group: Group) -> GroupExportScope {
        GroupExportScope(
            docs: listedDocs(of: group).filter { !$0.pool && $0.docKind != nil },
            channels: channels(of: group).filter { $0.kind == .text && rooms.membership(in: $0.room) == .joined }
        )
    }

    /// Decrypts what this account can read into one zip on this phone. Docs it can't open are skipped, and
    /// disappearing messages are left out. `progress` gets a line to show and a fraction done.
    public func exportGroup(
        _ group: Group,
        includeDocs: Bool,
        includeChat: Bool,
        includeFiles: Bool = true,
        progress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> GroupExportFile {
        // The group as it is now: this screen may be from before the role was taken away.
        await load()
        guard let group = self.group(group.room), canExport(group) else { throw GroupExportError.notAllowed }
        Self.removeUnsavedExports()
        let scope = exportScope(of: group)
        let docs = includeDocs ? scope.docs : []
        let channels = includeChat ? scope.channels : []
        guard !docs.isEmpty || !channels.isEmpty else { throw GroupExportError.nothingReadable }

        let folder = Self.exportsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = Self.fileSafe(group.name)
        let zipURL = folder.appendingPathComponent(safeName + ".zip")
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }

        // Read every doc first, so the space check knows how big its files are.
        var exports: [GroupDocExport] = []
        for (index, doc) in docs.enumerated() {
            try Task.checkCancellation()
            progress("Preparing document \(index + 1) of \(docs.count)", Double(index) / Double(max(docs.count, 1)) * 0.5)
            guard let kind = doc.docKind, let host = docHosts[kind],
                  let opened = try? await openDocState(doc, in: group),
                  let export = host.export(room: doc.room, replay: opened.state.replay) else { continue }
            var kept = export
            if !includeFiles { kept.attachments = [] }
            exports.append(kept)
        }
        let fileBytes = exports.flatMap(\.attachments).reduce(Int64(0)) { $0 + Int64($1.byteCount) }
        // The zip, plus one sealed and one opened copy of the largest file at a time, plus room for text.
        let largest = Int64(exports.flatMap(\.attachments).map(\.byteCount).max() ?? 0)
        let needed = fileBytes + 2 * largest + 20 * 1_048_576
        if let free = Self.freeSpace(at: folder), free < needed {
            throw GroupExportError.notEnoughSpace(neededMB: Int((needed - free) / 1_048_576) + 1)
        }

        var missing: [String] = []
        let zip = try ZipFileWriter(url: zipURL)
        var wrote = 0
        do {
            for (index, export) in exports.enumerated() {
                try Task.checkCancellation()
                progress("Preparing document \(index + 1) of \(exports.count)", 0.5 + Double(index) / Double(max(exports.count, 1)) * 0.3)
                let docName = zip.uniqueName("Documents/\(Self.fileSafe(export.title)).\(export.fileExtension)")
                try zip.add(docName, Data(export.text.utf8))
                wrote += 1
                let filesFolder = String(docName.dropLast(export.fileExtension.count + 1)) + " files"
                for attachment in export.attachments {
                    try Task.checkCancellation()
                    let plain = folder.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: plain) }
                    do {
                        let sealed = try await GroupDocAttachmentCrypto.fetch(attachment) { try await self.downloadAttachment(from: $0) }
                        defer { try? FileManager.default.removeItem(at: sealed) }
                        try GroupDocAttachmentCrypto.open(sealed, attachment: attachment, to: plain)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // One unreadable file doesn't stop the rest; it's listed as missing.
                        missing.append("\(export.title): \(attachment.filename)")
                        continue
                    }
                    try zip.add(zip.uniqueName("\(filesFolder)/\(Self.fileSafe(attachment.filename))"), file: plain)
                }
            }

            if !channels.isEmpty, let transcript {
                for (index, channel) in channels.enumerated() {
                    try Task.checkCancellation()
                    progress("Preparing #\(channel.name)", 0.8 + Double(index) / Double(channels.count) * 0.2)
                    var lines: [TranscriptLine] = []
                    var read = 0
                    do {
                        try await transcript.scan(channel: channel.room, limit: Self.exportMessageLimit) { page in
                            try Task.checkCancellation()
                            read += page.count
                            lines += page.filter { $0.expires == nil }
                        }
                        if read >= Self.exportMessageLimit { missing.append("#\(channel.name) (older messages)") }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Keep what was read; say the channel is incomplete.
                        missing.append("#\(channel.name)")
                    }
                    guard !lines.isEmpty else { continue }
                    try zip.add(zip.uniqueName("Chat/\(Self.fileSafe(channel.name)).txt"), Data(Self.chatText(lines).utf8))
                    wrote += 1
                }
            }

            guard wrote > 0 else { throw GroupExportError.nothingReadable }
            if !missing.isEmpty {
                try zip.add(zip.uniqueName("Not included.txt"), Data(("Couldn’t be read in full:\n" + missing.map { "- \($0)" }.joined(separator: "\n") + "\n").utf8))
            }
            try zip.finish()
        } catch ZipFileWriter.Failure.tooLarge {
            throw GroupExportError.tooLarge
        }
        progress("Ready", 1)
        finished = true
        let size = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return GroupExportFile(url: zipURL, byteCount: size, missing: missing)
    }

    /// A channel's messages oldest first, each thread's replies right after the message that started it.
    nonisolated static func chatText(_ lines: [TranscriptLine]) -> String {
        let sorted = lines.sorted { $0.date < $1.date }
        let roots = Set(sorted.compactMap(\.eventID))
        var replies: [String: [TranscriptLine]] = [:]
        var top: [TranscriptLine] = []
        for line in sorted {
            if let root = line.thread, roots.contains(root) { replies[root, default: []].append(line) } else { top.append(line) }
        }
        var out: [String] = []
        for line in top {
            out.append(chatLine(line))
            for reply in replies[line.eventID ?? ""] ?? [] { out.append(chatLine(reply)) }
        }
        return out.joined(separator: "\n") + "\n"
    }

    nonisolated static func chatLine(_ line: TranscriptLine) -> String {
        let stamp = line.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateSeparator(.dash).timeSeparator(.colon))
        let indent = line.thread == nil ? "" : "    ↳ "
        let head = "\(indent)[\(stamp)] @\(line.sender): "
        // Later lines of a multi-line message line up under its first, so they don't read as new messages.
        let pad = String(repeating: " ", count: head.count)
        let body = line.ref.preview.title.components(separatedBy: .newlines).enumerated()
            .map { $0.offset == 0 ? $0.element : pad + $0.element }
            .joined(separator: "\n")
        return head + body
    }

    /// A name that's safe as a file name everywhere: no slashes, colons or control characters, not empty,
    /// and at most 80 characters before its extension, which is kept.
    nonisolated static func fileSafe(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = name.unicodeScalars.map { banned.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .").union(.whitespaces))
        guard !cleaned.isEmpty else { return "Untitled" }
        let ext = (cleaned as NSString).pathExtension
        guard !ext.isEmpty, ext.count <= 10 else { return String(cleaned.prefix(80)) }
        let stem = String(cleaned.dropLast(ext.count + 1))
        return String(stem.prefix(80)) + "." + ext
    }

    nonisolated static func freeSpace(at url: URL) -> Int64? {
        #if os(iOS)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
        #else
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
        #endif
    }
}
