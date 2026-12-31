import Foundation
import SwiftUI

extension ObjectKey {
    /// Raw 32-byte key material for wrapping inside end-to-end encrypted group doc payloads.
    public var rawBytes: Data { bytes }
}

extension EnvironmentValues {
    /// Downloads raw encrypted attachment ciphertext for a group doc attachment `location`.
    @Entry public var groupDocBlobDownloader: (@Sendable (String) async throws -> Data)? = nil
    /// The group's own menu items for the open doc, such as Access, for a doc whose page has its own header.
    @Entry public var groupDocMenu: AnyView? = nil
    /// The screen a made-up doc should open on, for pictures. Always nil outside debug samples.
    @Entry public var docSamplePage: String? = nil
}

/// Encrypted file attachment referenced inside an end-to-end encrypted group Reader doc.
/// Filename, caption, byte size, location, and per-file `keyData` live solely inside the doc room.
public struct GroupDocAttachment: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let filename: String
    public let byteCount: Int
    public let location: String
    /// Where each piece of the sealed file is, in order, when it went up in more than one.
    public let parts: [String]?
    public let keyData: Data
    public let chunked: Bool
    public var caption: String?
    /// The folders it came in, outermost first. It's inside the doc's own encrypted text and never in the group's list
    /// of docs, which people who can't open this one can read.
    public var folder: [String]?
    /// It's one of the files of a doc that is a whole folder. Older versions show that doc as a list of files.
    public var inFolderDoc: Bool?
    /// The first file that was at this place, once its contents have been replaced. Marks are kept under it.
    public var lineage: UUID?

    public init(
        id: UUID,
        filename: String,
        byteCount: Int,
        location: String,
        keyData: Data,
        chunked: Bool,
        caption: String? = nil,
        folder: [String]? = nil,
        parts: [String]? = nil,
        inFolderDoc: Bool? = nil,
        lineage: UUID? = nil
    ) {
        self.lineage = lineage
        self.parts = parts
        self.inFolderDoc = inFolderDoc
        self.id = id
        self.filename = filename
        self.byteCount = byteCount
        self.location = location
        self.keyData = keyData
        self.chunked = chunked
        self.caption = caption
        self.folder = folder
    }

    /// The folders as they may be shown, since whoever added it could have written anything.
    public static func shownFolder(_ folder: [String]?) -> [String] {
        (folder ?? []).prefix(8).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }.filter { !$0.isEmpty }
    }

    /// The same file under another name. It keeps its ending, which is how it's opened.
    public func renamed(_ name: String) -> GroupDocAttachment {
        let ending = (filename as NSString).pathExtension
        let kept = ending.isEmpty || (name as NSString).pathExtension.lowercased() == ending.lowercased() ? name : "\(name).\(ending)"
        return GroupDocAttachment(
            id: id, filename: kept, byteCount: byteCount, location: location, keyData: keyData, chunked: chunked,
            caption: caption, folder: folder, parts: parts, inFolderDoc: inFolderDoc, lineage: lineage
        )
    }

    /// These sealed contents where `old` was: its name, caption and folder stay, with this file's ending.
    public func replacing(_ old: GroupDocAttachment) -> GroupDocAttachment {
        let ending = (filename as NSString).pathExtension
        let name = ending.isEmpty || (old.filename as NSString).pathExtension.lowercased() == ending.lowercased()
            ? old.filename : "\((old.filename as NSString).deletingPathExtension).\(ending)"
        return GroupDocAttachment(
            id: id, filename: name, byteCount: byteCount, location: location, keyData: keyData, chunked: chunked,
            caption: old.caption, folder: old.folder, parts: parts, inFolderDoc: old.inFolderDoc, lineage: old.lineage ?? old.id
        )
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, byteCount)), countStyle: .file)
    }

    public func objectKey() throws -> ObjectKey {
        try ObjectKey(bytes: keyData)
    }
}

/// On-device encryption and decryption for group doc attachments using fresh per-file `ObjectKey`s
/// with `ChunkedCipher` / `ContentCipher`, plus fenced block encoding inside `SharedBlock` text.
public enum GroupDocAttachmentCrypto {
    public static let fenceLanguage = "totality-attachment"
    /// What a file taken out of a folder's doc leaves in its place. Nothing brings the file back: adding it again gives it
    /// a new ID.
    public static let removedFile = "totality-file-removed"

    public struct SealedDraft: Sendable {
        public let id: UUID
        public let filename: String
        public let byteCount: Int
        public let keyData: Data
        public let chunked: Bool
        public let caption: String?
        public let sealedFile: URL

        public func attachment(locations: [String], folder: [String] = [], inFolderDoc: Bool = false) -> GroupDocAttachment {
            GroupDocAttachment(
                id: id,
                filename: filename,
                byteCount: byteCount,
                location: locations.first ?? "",
                keyData: keyData,
                chunked: chunked,
                caption: caption,
                folder: folder.isEmpty ? nil : GroupDocAttachment.shownFolder(folder),
                parts: locations.count > 1 ? locations : nil,
                inFolderDoc: inFolderDoc ? true : nil
            )
        }

        public func cleanup() {
            try? FileManager.default.removeItem(at: sealedFile)
        }
    }

    /// Encrypts `source` with a fresh per-file random `ObjectKey` into `destination` before upload.
    public static func sealFile(
        _ source: URL,
        filename: String,
        caption: String? = nil,
        to destination: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> SealedDraft {
        let attachmentID = UUID()
        let key = try ObjectKey.generate()
        let values = try source.resourceValues(forKeys: [.fileSizeKey])
        let byteCount = max(0, values.fileSize ?? 0)
        let output = destination ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("totality-sealed-\(attachmentID.uuidString.lowercased()).bin")
        try? FileManager.default.removeItem(at: output)
        let cleanCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCaption = cleanCaption?.isEmpty == false ? cleanCaption : nil

        do {
            try Task.checkCancellation()
            if byteCount > 0 {
                try ChunkedCipher.seal(file: source, to: output, key: key, objectID: attachmentID) { written in
                    progress?(min(1, Double(written) / Double(byteCount)))
                }
                return SealedDraft(
                    id: attachmentID,
                    filename: filename,
                    byteCount: byteCount,
                    keyData: key.rawBytes,
                    chunked: true,
                    caption: normalizedCaption,
                    sealedFile: output
                )
            } else {
                let sealed = try ContentCipher.seal(Data(), key: key, objectID: attachmentID)
                try sealed.write(to: output, options: .atomic)
                progress?(1)
                return SealedDraft(
                    id: attachmentID,
                    filename: filename,
                    byteCount: 0,
                    keyData: key.rawBytes,
                    chunked: false,
                    caption: normalizedCaption,
                    sealedFile: output
                )
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// The chat server refuses anything over about 24 MB at once, so a bigger sealed file goes up in pieces.
    /// Just under what the server takes, so a file that fits goes whole and older versions of Totality can open it.
    public static let partSize = 20_000_000
    /// More pieces than any real file has, since whoever wrote the attachment could have put anything in it.
    static let mostParts = 4096

    /// Sends a sealed file a piece at a time, and says where each piece went. A piece is only ever ciphertext.
    public static func send(
        _ sealed: URL, partSize: Int = partSize, progress: @escaping @Sendable (Double) -> Void,
        piece send: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> String
    ) async throws -> [String] {
        let total = try sealed.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard total > partSize else { return [try await send(sealed, progress)] }
        guard total <= partSize * mostParts else { throw SharedRoomError.failed("That file is too big to add.") }
        let file = try FileHandle(forReadingFrom: sealed)
        defer { try? file.close() }
        var locations: [String] = [], sent = 0
        while sent < total {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: partSize), !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            let part = sealed.deletingLastPathComponent().appendingPathComponent("totality-part-\(UUID().uuidString.lowercased()).bin")
            defer { try? FileManager.default.removeItem(at: part) }
            try data.write(to: part)
            let before = sent
            locations.append(try await send(part) { progress((Double(before) + $0 * Double(data.count)) / Double(total)) })
            sent += data.count
        }
        return locations
    }

    /// Where a file that was opened is kept, still sealed, until `sweepDecryptedStaging`.
    public static func fetchedPlace(of attachment: GroupDocAttachment) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("totality-fetched-\(attachment.id.uuidString.lowercased()).bin")
    }

    /// Brings the sealed file back together in the temporary folder. Whoever asked removes it. Nothing here is
    /// trusted: opening it checks every byte.
    public static func fetch(
        _ attachment: GroupDocAttachment, piece get: @Sendable (String) async throws -> Data
    ) async throws -> URL {
        let locations = attachment.parts.flatMap { $0.isEmpty ? nil : $0 } ?? [attachment.location]
        guard locations.count <= mostParts else { throw CocoaError(.fileReadCorruptFile) }
        let sealed = FileManager.default.temporaryDirectory
            .appendingPathComponent("totality-fetched-\(UUID().uuidString.lowercased()).bin")
        try Data().write(to: sealed)
        do {
            let file = try FileHandle(forWritingTo: sealed)
            defer { try? file.close() }
            for location in locations {
                try Task.checkCancellation()
                try file.write(contentsOf: try await get(location))
            }
            return sealed
        } catch {
            try? FileManager.default.removeItem(at: sealed)
            throw error
        }
    }

    private static let launchFolderPrefix = "totality-attachments-"
    private static let launchFolderID = UUID().uuidString.lowercased()

    /// Per-launch temporary directory holding decrypted group doc attachments.
    public static var decryptedLaunchDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(launchFolderPrefix)\(launchFolderID)", isDirectory: true)
    }

    /// Decrypts ciphertext bytes on device using the attachment's per-file key and authenticated ID.
    public static func open(_ sealed: URL, attachment: GroupDocAttachment, to plainFile: URL) throws {
        let key = try attachment.objectKey()
        if attachment.chunked {
            let reader = try ChunkedCipher.Reader(file: sealed, key: key, objectID: attachment.id)
            try reader.verifyAll()
            try reader.copyPlain(to: plainFile)
        } else {
            let plain = try ContentCipher.open(try Data(contentsOf: sealed), key: key, objectID: attachment.id)
            try? FileManager.default.removeItem(at: plainFile)
            try plain.write(to: plainFile, options: [.atomic, .completeFileProtection])
        }
    }

    /// Decrypts `attachment` into this launch's protected temporary folder and returns the plain file URL.
    public static func openToLaunchTemp(_ sealed: URL, attachment: GroupDocAttachment) throws -> URL {
        let safeName = (attachment.filename as NSString).lastPathComponent
        let folder = decryptedLaunchDirectory
            .appendingPathComponent(attachment.id.uuidString.lowercased(), isDirectory: true)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        let destination = folder.appendingPathComponent(safeName.isEmpty ? "file" : safeName)
        do {
            try open(sealed, attachment: attachment, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Deletes the current launch's decrypted attachment staging directory.
    public static func cleanupDecryptedLaunchDirectory() {
        try? FileManager.default.removeItem(at: decryptedLaunchDirectory)
    }

    /// Removes leftover decrypted attachment folders from prior launches (or all launches when `includingCurrentLaunch` is true).
    public static func sweepDecryptedStaging(includingCurrentLaunch: Bool = false) {
        let files = FileManager.default
        let temp = files.temporaryDirectory
        let currentName = "\(launchFolderPrefix)\(launchFolderID)"
        guard let entries = try? files.contentsOfDirectory(atPath: temp.path) else { return }
        for name in entries {
            if name.hasPrefix("totality-attachment-") || name.hasPrefix("totality-part-") || name.hasPrefix("totality-fetched-") {
                try? files.removeItem(at: temp.appendingPathComponent(name))
            } else if name.hasPrefix(launchFolderPrefix), includingCurrentLaunch || name != currentName {
                try? files.removeItem(at: temp.appendingPathComponent(name))
            }
        }
    }

    /// Encodes an attachment reference as a single fenced Markdown block so `DocBlocks` keeps it intact.
    public static func blockText(for attachment: GroupDocAttachment) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let payload = try encoder.encode(attachment).base64EncodedString()
        return "```\(fenceLanguage)\n\(payload)\n```"
    }

    /// Parses a fenced attachment block, returning nil for ordinary prose/code blocks.
    public static func parseBlock(_ blockText: String) -> GroupDocAttachment? {
        let normalized = blockText.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "```\(fenceLanguage)\n"
        let suffix = "\n```"
        guard normalized.hasPrefix(prefix), normalized.hasSuffix(suffix) else { return nil }
        let inner = String(normalized.dropFirst(prefix.count).dropLast(suffix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = Data(base64Encoded: inner) else { return nil }
        return try? JSONDecoder().decode(GroupDocAttachment.self, from: json)
    }

    /// Separates attachment blocks from prose blocks for rendering and editing.
    public static func partition(_ blocks: [String]) -> (attachments: [GroupDocAttachment], prose: [String]) {
        var attachments: [GroupDocAttachment] = []
        var prose: [String] = []
        for block in blocks {
            if let attachment = parseBlock(block) {
                attachments.append(attachment)
            } else {
                prose.append(block)
            }
        }
        return (attachments, prose)
    }
}
