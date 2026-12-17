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

    public var errorDescription: String? {
        switch self {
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
}

extension GroupsModel {
    /// Where unsaved exports wait. Cleared when an export is saved, cancelled or left, and at the next export.
    static var exportsDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("GroupExports", isDirectory: true)
    }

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
            docs: docs(of: group).filter { !$0.pool && $0.docKind != nil },
            channels: channels(of: group).filter { $0.kind == .text }
        )
    }

    /// Decrypts what this account can read into one zip on this phone. Docs it can't open are skipped, and
    /// disappearing messages are left out. `progress` gets a line to show and a fraction done.
    public func exportGroup(
        _ group: Group,
        includeDocs: Bool,
        includeChat: Bool,
        progress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> GroupExportFile {
        guard canExport(group) else { throw GroupExportError.notAllowed }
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
            exports.append(export)
        }
        let fileBytes = exports.flatMap(\.attachments).reduce(Int64(0)) { $0 + Int64($1.byteCount) }
        // The zip, plus one sealed and one opened copy of the largest file at a time, plus room for text.
        let largest = Int64(exports.flatMap(\.attachments).map(\.byteCount).max() ?? 0)
        let needed = fileBytes + 2 * largest + 20 * 1_048_576
        if let free = Self.freeSpace(at: folder), free < needed {
            throw GroupExportError.notEnoughSpace(neededMB: Int((needed - free) / 1_048_576) + 1)
        }

        let zip = try ZipFileWriter(url: zipURL)
        var wrote = 0
        for (index, export) in exports.enumerated() {
            try Task.checkCancellation()
            progress("Preparing document \(index + 1) of \(exports.count)", 0.5 + Double(index) / Double(max(exports.count, 1)) * 0.3)
            let base = Self.fileSafe(export.title)
            try zip.add(zip.uniqueName("Documents/\(base).\(export.fileExtension)"), Data(export.text.utf8))
            wrote += 1
            for attachment in export.attachments {
                try Task.checkCancellation()
                let sealed = try await downloadAttachment(from: attachment.location)
                let plain = folder.appendingPathComponent(UUID().uuidString)
                try GroupDocAttachmentCrypto.open(sealed, attachment: attachment, to: plain)
                defer { try? FileManager.default.removeItem(at: plain) }
                try zip.add(zip.uniqueName("Documents/\(base) files/\(Self.fileSafe(attachment.filename))"), file: plain)
            }
        }

        if !channels.isEmpty, let transcript {
            for (index, channel) in channels.enumerated() {
                try Task.checkCancellation()
                progress("Preparing #\(channel.name)", 0.8 + Double(index) / Double(channels.count) * 0.2)
                var lines: [String] = []
                do {
                    try await transcript.scan(channel: channel.room) { page in
                        try Task.checkCancellation()
                        for line in page where line.expires == nil {
                            lines.append(Self.chatLine(line))
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    continue
                }
                guard !lines.isEmpty else { continue }
                try zip.add(zip.uniqueName("Chat/\(channel.name).txt"), Data((lines.joined(separator: "\n") + "\n").utf8))
                wrote += 1
            }
        }

        guard wrote > 0 else { throw GroupExportError.nothingReadable }
        try zip.finish()
        progress("Ready", 1)
        finished = true
        let size = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return GroupExportFile(url: zipURL, byteCount: size)
    }

    nonisolated static func chatLine(_ line: TranscriptLine) -> String {
        let stamp = line.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateSeparator(.dash).timeSeparator(.colon))
        let indent = line.thread == nil ? "" : "    ↳ "
        return "\(indent)[\(stamp)] @\(line.sender): \(line.ref.preview.title)"
    }

    /// A name that's safe as a file name everywhere: no slashes, colons or control characters, and not empty.
    nonisolated static func fileSafe(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = name.unicodeScalars.map { banned.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .").union(.whitespaces))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(80))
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
