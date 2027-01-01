import Foundation

/// A module's entry in the registry. Modules never import each other; this is how they meet.
public protocol ContentHandler: Sendable {
    var module: ModuleID { get }
    var kinds: Set<ContentKind> { get }
}

/// A module whose content other modules can attach. Refs are the only thing that crosses over.
public protocol ContentProvider: ContentHandler {
    func attachable() async throws -> [ContentRef]
    /// The ref as it is now, or nil if the content is gone.
    func current(_ ref: ContentRef) async throws -> ContentRef?
}

/// A module that takes content another module hands it. The sender only gets a ref back, and `current`
/// tells it whether that content is still there.
public protocol ContentReceiver: ContentProvider {
    func receive(noteTitled title: String, body: String) async throws -> ContentRef
    func receive(file data: Data, named filename: String) async throws -> ContentRef
}

/// A module that keeps its content up to date ahead of being opened, so opening it never waits: the app
/// asks at launch, on coming back, every minute while it's in front, and when iOS lets it refresh in the
/// background.
public protocol ModuleRefresher: ContentHandler {
    /// Fetches what's new without showing that it's doing so, and returns once it's done or gave up.
    func refreshAhead() async
}

public enum ModuleRegistryError: Error, Equatable {
    case duplicateModule(ModuleID)
    case duplicateKind(ContentKind)
    case duplicateGroupDocKind(GroupDocKind)
}

/// Resolves a `ContentRef` to the module that handles it. Built once at launch and never changed.
public struct ModuleRegistry: Sendable {
    private let byKind: [ContentKind: any ContentHandler]
    let handlers: [any ContentHandler]
    /// Public profiles, which Account looks up. Account isn't a content module, so it has its own slot.
    public let profiles: (any ProfileDirectory)?

    public let documentEditor: (any DocumentEditing)?
    public let groupTranscript: (any GroupTranscript)?
    public let groupEvents: (any GroupEventSource)?
    public let groupDocHosts: [GroupDocKind: any GroupDocHosting]
    /// Synced blocks for group docs, lent by Groups.
    public let syncedBlocks: SyncedBlockLookup?
    /// Publishing group docs and public form links, when signed in.
    public let publishing: PublishingContext?
    /// Module alert openers keyed by module ID (AlertRouter).
    private let alertOpeners: [ModuleID: any AlertOpening]

    public init(handlers: [any ContentHandler], profiles: (any ProfileDirectory)? = nil, groupEvents: (any GroupEventSource)? = nil,
                documentEditor: (any DocumentEditing)? = nil, groupTranscript: (any GroupTranscript)? = nil,
                groupDocHosts: [any GroupDocHosting] = [], syncedBlocks: SyncedBlockLookup? = nil, publishing: PublishingContext? = nil,
                alertOpeners: [any AlertOpening] = []) throws {
        self.syncedBlocks = syncedBlocks
        self.publishing = publishing
        var openerMap: [ModuleID: any AlertOpening] = [:]
        for handler in handlers {
            if let opener = handler as? any AlertOpening { openerMap[opener.module] = opener }
        }
        for opener in alertOpeners { openerMap[opener.module] = opener }
        self.alertOpeners = openerMap
        self.groupTranscript = groupTranscript
        self.documentEditor = documentEditor
        self.groupEvents = groupEvents
        self.profiles = profiles
        var hosts: [GroupDocKind: any GroupDocHosting] = [:]
        for host in groupDocHosts {
            guard hosts[host.docKind] == nil else {
                throw ModuleRegistryError.duplicateGroupDocKind(host.docKind)
            }
            hosts[host.docKind] = host
        }
        self.groupDocHosts = hosts
        var modules = Set<ModuleID>()
        var byKind: [ContentKind: any ContentHandler] = [:]
        for handler in handlers {
            guard modules.insert(handler.module).inserted else {
                throw ModuleRegistryError.duplicateModule(handler.module)
            }
            for kind in handler.kinds {
                guard byKind[kind] == nil else { throw ModuleRegistryError.duplicateKind(kind) }
                byKind[kind] = handler
            }
        }
        self.byKind = byKind
        self.handlers = handlers
    }

    public func groupDocHost(for kind: GroupDocKind) -> (any GroupDocHosting)? {
        groupDocHosts[kind]
    }

    /// Nil means nothing installed can open this, so callers show the preview chip alone.
    public func handler(for ref: ContentRef) -> (any ContentHandler)? {
        guard let handler = byKind[ref.kind], handler.module == ref.module else { return nil }
        return handler
    }

    /// What a module can attach, which is everything except its own content.
    public func providers(for module: ModuleID) -> [any ContentProvider] {
        handlers.compactMap { $0 as? any ContentProvider }.filter { $0.module != module }
    }

    /// One module's own content, when it's installed and can hand any over. Not `providers(for:)`, which is every
    /// module but that one.
    public func provider(of module: ModuleID) -> (any ContentProvider)? {
        handlers.lazy.compactMap { $0 as? any ContentProvider }.first { $0.module == module }
    }

    /// The module that keeps what `module` hands over, which is never `module` itself.
    public func receiver(for module: ModuleID) -> (any ContentReceiver)? {
        handlers.compactMap { $0 as? any ContentReceiver }.first { $0.module != module }
    }

    /// Every module that keeps itself up to date ahead of being opened.
    public var refreshers: [any ModuleRefresher] {
        handlers.compactMap { $0 as? any ModuleRefresher }
    }

    /// Every module that can say what's on the person's calendar.
    public var busySources: [any BusyTimeSource] {
        handlers.compactMap { $0 as? any BusyTimeSource }
    }

    public var agendas: [any AgendaProvider] {
        handlers.compactMap { $0 as? any AgendaProvider }
    }

    /// Everything on the calendar from `start` up to `end`, from every module that keeps one.
    public func agenda(from start: Date, to end: Date) async -> [AgendaItem] {
        var items: [AgendaItem] = []
        for provider in agendas { items += await provider.agenda(from: start, to: end) }
        return items
    }

    /// Every module that can be searched, in the order they were registered.
    public var searchers: [any ModuleSearcher] {
        handlers.compactMap { $0 as? any ModuleSearcher }
    }

    /// Returns the registered alert opener for `module`, if any.
    public func opener(for module: ModuleID) -> (any AlertOpening)? {
        alertOpeners[module]
    }

    /// Opens an alert target through its owning module's single opener.
    @MainActor
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard let opener = alertOpeners[target.module] else { return .notHere }
        return await opener.open(target, request: request)
    }
}
