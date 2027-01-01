import Foundation

/// A selectable library item. For a note, byteCount is the source size, since its PDF is made on selection.
public struct ReaderAttachment: Codable, Identifiable, Equatable, Sendable {
    public let ref: ContentRef
    public let filename: String
    public let mimeType: String
    public let detail: String
    public let byteCount: Int
    /// Which version was chosen, for a file kept somewhere that can change under it.
    public let revision: String?
    public var id: UUID { ref.id }
    public var makesPDF: Bool { ref.kind == .note }
    /// The most that's read whole into memory to go in a chat.
    public static let largest = 64 * 1024 * 1024

    /// Reject over-budget input before opening it. A note also needs room for the PDF container.
    public func fits(in maxBytes: Int) -> Bool {
        byteCount >= 0 && maxBytes >= byteCount && (!makesPDF || maxBytes > 0)
    }

    public init(ref: ContentRef, filename: String, mimeType: String, detail: String, byteCount: Int, revision: String? = nil) {
        self.ref = ref
        self.filename = filename
        self.mimeType = mimeType
        self.detail = detail
        self.byteCount = byteCount
        self.revision = revision
    }
}

/// A folder of the Reader's library, linked Google Drive ones included.
public struct ReaderPlace: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let title: String
    public let detail: String?
    /// Where it is, when that isn't the library itself. Only the Reader reads it.
    public let origin: String?

    public init(id: UUID, title: String, detail: String? = nil, origin: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.origin = origin
    }
}

/// One level of the library.
public struct ReaderPage: Equatable, Sendable {
    public let folders: [ReaderPlace]
    public let files: [ReaderAttachment]
    /// Whether a search can also look inside Google Drive files, which sends Google the words.
    public let canAskDrive: Bool

    public init(folders: [ReaderPlace] = [], files: [ReaderAttachment] = [], canAskDrive: Bool = false) {
        self.folders = folders
        self.files = files
        self.canAskDrive = canAskDrive
    }
}

public protocol ReaderAttachmentSource: ContentHandler {
    /// Everything that can go somewhere, whatever folder it's in.
    func mailAttachments() async throws -> [ReaderAttachment]
    /// What's in a folder, or at the top of the library.
    func page(in folder: ReaderPlace?) async throws -> ReaderPage
    /// A folder as it is right now, to take all of it: never an older list, nor anything that's only reached from here.
    func wholePage(in folder: ReaderPlace) async throws -> ReaderPage
    /// Everything a search finds, whatever folder it's in. Google is asked only when `askingDrive`, which is
    /// the person's choice: it's sent their words.
    func find(_ query: String, askingDrive: Bool) async throws -> ReaderPage
    func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) async throws -> Data
    /// Writes a plain copy into `ReaderCopies`, a piece at a time, so a big book never fills the memory.
    /// Whoever asked removes it.
    func copy(_ item: ReaderAttachment) async throws -> URL
    /// Your own writing as words and photos, to start a group doc with. Nil for anything else.
    func writing(_ item: ReaderAttachment) async throws -> GroupDocText?
    /// One thing as it is now, or nil when it's no longer there.
    func original(_ id: UUID) async throws -> ReaderAttachment?
    /// A cheap mark of each, from its listing: no file's contents are read.
    func stamps(of items: [ReaderAttachment]) async throws -> [UUID: String]
}

extension ReaderAttachmentSource {
    public func writing(_ item: ReaderAttachment) async throws -> GroupDocText? { nil }
    public func original(_ id: UUID) async throws -> ReaderAttachment? { try await mailAttachments().first { $0.id == id } }
    public func stamps(of items: [ReaderAttachment]) async throws -> [UUID: String] {
        Dictionary(items.map { ($0.id, "\($0.byteCount)/\($0.revision ?? "")") }, uniquingKeysWith: { first, _ in first })
    }

    public func page(in folder: ReaderPlace?) async throws -> ReaderPage { ReaderPage(files: try await mailAttachments()) }
    public func wholePage(in folder: ReaderPlace) async throws -> ReaderPage { try await page(in: folder) }

    public func find(_ query: String, askingDrive: Bool) async throws -> ReaderPage {
        ReaderPage(files: try await mailAttachments().filter { $0.ref.preview.title.localizedCaseInsensitiveContains(query) })
    }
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
