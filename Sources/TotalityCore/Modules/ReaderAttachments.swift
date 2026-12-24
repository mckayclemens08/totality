import Foundation

/// A selectable library item. For a note, byteCount is the source size, since its PDF is made on selection.
public struct ReaderAttachment: Identifiable, Equatable, Sendable {
    public let ref: ContentRef
    public let filename: String
    public let mimeType: String
    public let detail: String
    public let byteCount: Int
    public var id: UUID { ref.id }
    public var makesPDF: Bool { ref.kind == .note }
    /// The most that's read whole into memory to go in a chat.
    public static let largest = 64 * 1024 * 1024

    /// Reject over-budget input before opening it. A note also needs room for the PDF container.
    public func fits(in maxBytes: Int) -> Bool {
        byteCount >= 0 && maxBytes >= byteCount && (!makesPDF || maxBytes > 0)
    }

    public init(ref: ContentRef, filename: String, mimeType: String, detail: String, byteCount: Int) {
        self.ref = ref
        self.filename = filename
        self.mimeType = mimeType
        self.detail = detail
        self.byteCount = byteCount
    }
}

public protocol ReaderAttachmentSource: ContentHandler {
    func mailAttachments() async throws -> [ReaderAttachment]
    func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) async throws -> Data
    /// Writes a plain copy into `ReaderCopies`, a piece at a time, so a big book never fills the memory.
    /// Whoever asked removes it.
    func copy(_ item: ReaderAttachment) async throws -> URL
}

/// Plain copies on their way somewhere, such as a group's Docs, which seals its own. Gone once they're there.
public enum ReaderCopies {
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("totality-reader-copies", isDirectory: true)

    /// An empty place for a file with this name.
    public static func place(named filename: String) throws -> URL {
        let folder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        #if os(iOS)
        let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.completeUnlessOpen]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        let name = filename.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return folder.appendingPathComponent(name.hasPrefix(".") ? "File" + name : name)
    }

    /// Leaves any file that isn't one of these copies alone.
    public static func remove(_ copy: URL) {
        let home = copy.deletingLastPathComponent()
        guard home.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: home)
    }

    /// At launch: whatever an app that was closed midway left behind.
    public static func sweep() { try? FileManager.default.removeItem(at: folder) }
}

public enum ReaderAttachmentError: Error, Equatable {
    case tooLarge, missing, changed
}

extension ModuleRegistry {
    public var readerAttachments: (any ReaderAttachmentSource)? {
        handlers.lazy.compactMap { $0 as? any ReaderAttachmentSource }.first
    }
}
