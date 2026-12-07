import Foundation
import TotalityCore

/// Photos' entry in the registry. Attachments refer to the owner's kept photos and videos.
public struct PhotosModule: ContentHandler {
    public let module = ModuleID.photos
    public let kinds: Set<ContentKind> = [.photo]
    private let library: @MainActor @Sendable () -> PhotoLibrary?
    private let refresh: @Sendable () async -> Void

    /// `refresh` brings the library list up to date, quietly. It never starts backing up the camera roll.
    public init(library: @escaping @MainActor @Sendable () -> PhotoLibrary? = { nil },
                refresh: @escaping @Sendable () async -> Void = {}) {
        self.library = library
        self.refresh = refresh
    }
}

extension PhotosModule: ContentProvider {
    public func attachable() async throws -> [ContentRef] {
        try await attachedPhotos().map(Self.attachment)
    }

    public func current(_ ref: ContentRef) async throws -> ContentRef? {
        guard ref.module == module, ref.kind == .photo, ref.keyRef == .crk(objectID: ref.id) else { return nil }
        guard let current = await library() else { throw PhotoError.closed }
        let photo = try await current.attachedPhoto(ref.id)
        guard await library() === current else { throw PhotoError.closed }
        return photo.map(Self.attachment)
    }

    private func attachedPhotos() async throws -> [PhotoItem] {
        guard let current = await library() else { throw PhotoError.closed }
        let photos = try await current.cachedHomePreview()
        guard await library() === current else { throw PhotoError.closed }
        return photos.filter { !$0.isWaiting }
    }

    private static func attachment(_ item: PhotoItem) -> ContentRef {
        let title = item.details.caption.flatMap { $0.isEmpty ? nil : $0 } ?? (item.details.isVideo ? "Video" : "Photo")
        return ContentRef(module: .photos, kind: .photo, id: item.id, keyRef: .crk(objectID: item.id), preview: .init(title: title))
    }
}

/// The app keeps this module fresh before it's opened, through `AppRefresh`, without showing it.
extension PhotosModule: ModuleRefresher {
    public func refreshAhead() async {
        await refresh()
    }
}

/// Photos in the home search: captions and album names, on this device only.
public struct PhotosSearcher: ModuleSearcher {
    public let module = ModuleID.photos
    public let kinds: Set<ContentKind> = []
    private let find: @Sendable (String) async -> [SearchHit]

    public init(model: PhotosModel) {
        find = { query in await model.searchHits(query) }
    }

    public func search(_ query: String) async throws -> [SearchHit] { await find(query) }
}
