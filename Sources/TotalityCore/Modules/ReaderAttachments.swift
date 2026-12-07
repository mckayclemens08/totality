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
}

public enum ReaderAttachmentError: Error, Equatable {
    case tooLarge, missing, changed
}

extension ModuleRegistry {
    public var readerAttachments: (any ReaderAttachmentSource)? {
        handlers.lazy.compactMap { $0 as? any ReaderAttachmentSource }.first
    }
}
