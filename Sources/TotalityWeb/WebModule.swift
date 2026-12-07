import TotalityCore

/// Web's entry in the registry. Only saved bookmarks can be attached.
public struct WebModule: ContentHandler {
    public let module = ModuleID.web
    public let kinds: Set<ContentKind> = [.bookmark]
    private let vault: WebVault?
    private let refresh: @Sendable () async -> Void

    /// `refresh` brings bookmarks up to date, quietly.
    public init(vault: WebVault? = nil, refresh: @escaping @Sendable () async -> Void = {}) {
        self.vault = vault
        self.refresh = refresh
    }
}

extension WebModule: ContentProvider {
    public func attachable() async throws -> [ContentRef] {
        try await vault?.attachableBookmarks().filter(Self.isAttachable).map(Self.attachment) ?? []
    }

    public func current(_ ref: ContentRef) async throws -> ContentRef? {
        try await bookmark(for: ref).map(Self.attachment)
    }

    public func bookmark(for ref: ContentRef) async throws -> WebBookmark? {
        guard ref.module == module, ref.kind == .bookmark, ref.keyRef == .crk(objectID: ref.id) else { return nil }
        guard let vault else { throw WebVaultError.closed }
        guard let bookmark = try await vault.attachedBookmark(ref.id), Self.isAttachable(bookmark) else { return nil }
        return bookmark
    }

    private static func isAttachable(_ bookmark: WebBookmark) -> Bool {
        ContentLink.destination(for: bookmark.url) == .web
    }

    private static func attachment(_ bookmark: WebBookmark) -> ContentRef {
        ContentRef(module: .web, kind: .bookmark, id: bookmark.id, keyRef: .crk(objectID: bookmark.id),
                   preview: .init(title: bookmark.displayTitle))
    }
}

/// The app keeps this module fresh before it's opened, through `AppRefresh`, without showing it.
extension WebModule: ModuleRefresher {
    public func refreshAhead() async {
        await refresh()
    }
}

/// Web in the home search: bookmarks, which are already open on this device.
public struct WebSearcher: ModuleSearcher {
    public let module = ModuleID.web
    public let kinds: Set<ContentKind> = []
    private let find: @Sendable (String) async -> [SearchHit]

    public init(model: WebModel) {
        find = { query in await model.searchHits(query) }
    }

    public func search(_ query: String) async throws -> [SearchHit] { await find(query) }
}
