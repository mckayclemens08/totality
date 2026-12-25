import Foundation
import SwiftUI

extension ObjectKey {
    /// Raw 32-byte key material for wrapping inside end-to-end encrypted group doc payloads.
    public var rawBytes: Data { bytes }
}

extension EnvironmentValues {
    /// Downloads raw encrypted attachment ciphertext for a group doc attachment `location`.
    @Entry public var groupDocBlobDownloader: (@Sendable (String) async throws -> Data)? = nil
}

/// Encrypted file attachment referenced inside an end-to-end encrypted group Reader doc.
/// Filename, caption, byte size, location, and per-file `keyData` live solely inside the doc room.
public struct GroupDocAttachment: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let filename: String
    public let byteCount: Int
    public let location: String
    public let keyData: Data
    public let chunked: Bool
    public var caption: String?
    /// The folders it came in, outermost first. It's inside the doc's own encrypted text and never in the group's list
    /// of docs, which people who can't open this one can read.
    public var folder: [String]?

    public init(
        id: UUID,
        filename: String,
        byteCount: Int,
        location: String,
        keyData: Data,
        chunked: Bool,
        caption: String? = nil,
        folder: [String]? = nil
    ) {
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

    public struct SealedDraft: Sendable {
        public let id: UUID
        public let filename: String
        public let byteCount: Int
        public let keyData: Data
        public let chunked: Bool
        public let caption: String?
        public let sealedFile: URL

        public func attachment(location: String, folder: [String] = []) -> GroupDocAttachment {
            GroupDocAttachment(
                id: id,
                filename: filename,
                byteCount: byteCount,
                location: location,
                keyData: keyData,
                chunked: chunked,
                caption: caption,
                folder: folder.isEmpty ? nil : GroupDocAttachment.shownFolder(folder)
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

    private static let launchFolderPrefix = "totality-attachments-"
    private static let launchFolderID = UUID().uuidString.lowercased()

    /// Per-launch temporary directory holding decrypted group doc attachments.
    public static var decryptedLaunchDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(launchFolderPrefix)\(launchFolderID)", isDirectory: true)
    }

    /// Decrypts ciphertext bytes on device using the attachment's per-file key and authenticated ID.
    public static func open(_ sealedData: Data, attachment: GroupDocAttachment, to plainFile: URL) throws {
        let key = try attachment.objectKey()
        if attachment.chunked {
            let tempSealed = FileManager.default.temporaryDirectory
                .appendingPathComponent("totality-open-\(UUID().uuidString.lowercased()).bin")
            defer { try? FileManager.default.removeItem(at: tempSealed) }
            try sealedData.write(to: tempSealed, options: .atomic)
            let reader = try ChunkedCipher.Reader(file: tempSealed, key: key, objectID: attachment.id)
            try reader.verifyAll()
            try reader.copyPlain(to: plainFile)
        } else {
            let plain = try ContentCipher.open(sealedData, key: key, objectID: attachment.id)
            try? FileManager.default.removeItem(at: plainFile)
            try plain.write(to: plainFile, options: [.atomic, .completeFileProtection])
        }
    }

    /// Decrypts `attachment` into this launch's protected temporary folder and returns the plain file URL.
    public static func openToLaunchTemp(_ sealedData: Data, attachment: GroupDocAttachment) throws -> URL {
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
            try open(sealedData, attachment: attachment, to: destination)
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
            if name.hasPrefix("totality-attachment-") {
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
