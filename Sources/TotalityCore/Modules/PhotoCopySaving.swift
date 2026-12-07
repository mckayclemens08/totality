import Foundation

/// Identifies the original inside a sealed library receipt, independently of the view that opened it.
public enum PhotoCopySource: Codable, Equatable, Sendable {
    case message(room: String, event: String)
    case post(id: UUID, media: String)
}

/// A fresh check after staging and a synchronous check at the publication point.
public struct PhotoCopyAccess: Sendable {
    public let recheck: @MainActor @Sendable () async throws -> Void
    public let isCurrent: @MainActor @Sendable () -> Bool

    public init(
        recheck: @escaping @MainActor @Sendable () async throws -> Void,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) {
        self.recheck = recheck
        self.isCurrent = isCurrent
    }
}

/// The receiving library. The source checks permission when opening the bytes and again before they are kept.
@MainActor
public protocol PhotoCopySaver: AnyObject, Sendable {
    func savePhotoCopy(_ data: Data, from source: PhotoCopySource, access: PhotoCopyAccess) async throws
}

public enum PhotoCopyError: Error, Equatable {
    case unavailable, unreadable
}

public enum PhotoCopyState: Equatable, Sendable {
    case saving, saved, failed, unavailable
}
