import Foundation
import Observation

/// Advances a module's monotonic revision ONLY when its observed state fingerprint actually changes.
public struct AlertRevisionTracker: Sendable {
    public private(set) var revision = 0
    private var lastFingerprint = ""

    public init() {}

    @discardableResult
    public mutating func update(_ fingerprint: String) -> Bool {
        guard fingerprint != lastFingerprint else { return false }
        lastFingerprint = fingerprint
        revision += 1
        return true
    }
}

/// What a module's single alert opener reports after attempting to show a target.
public enum AlertOpenResult: Equatable, Sendable {
    /// The exact item exists in the module's data and is now selected; its screen shows it.
    case opened
    /// The item is not in the module's data yet (still syncing or transient failure).
    /// Keep the request alive and retry automatically when data changes.
    case notHere
    /// The module knows for certain that the item was deleted, expired, or access ended.
    case gone(String)
}

/// Implemented by modules that handle notification taps. Modules never import each other;
/// they meet through `ModuleRegistry` and `AlertRouter`.
@MainActor
public protocol AlertOpening: AnyObject, Sendable {
    nonisolated var module: ModuleID { get }
    /// Selects the exact item in the module's own data, switching mailbox, group, channel,
    /// or thread as needed. Return `.opened` only once the item exists and is selected.
    func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult
}

/// The single alert router for the whole app (Claude, 2026-12-26).
///
/// The newest tap wins. There is no queue:
/// - Tapping a second alert replaces the earlier request immediately.
/// - Navigating anywhere else by hand (`navigateManually()`) drops the current request.
/// - Survives launch, unlock, and same-account key transitions (`reset(keepForOwner:)`).
/// - Dropped on sign-out or account switch (`reset()`).
/// - `.notHere` keeps the request active with no time limit and retries on module updates.
/// - `.gone(words)` ends the request and surfaces `goneNotice` once.
@MainActor
@Observable
public final class AlertRouter {
    public static let shared = AlertRouter()

    public enum State: Equatable, Sendable {
        case finding
        case arriving
        case open
        case gone
    }

    public struct Request: Equatable, Identifiable, Sendable {
        public let id: UUID
        public let owner: String?
        public var target: NotificationTarget
        public var state: State

        public init(id: UUID = UUID(), owner: String?, target: NotificationTarget, state: State = .finding) {
            self.id = id
            self.owner = owner
            self.target = target
            self.state = state
        }
    }

    public private(set) var current: Request?
    public private(set) var owner: String?
    /// Plain notice for the last request that ended with `.gone(words)`. Cleared when consumed.
    public var goneNotice: String?

    /// Invoked whenever a request needs its destination module brought onto screen (`.opened` or `.arriving`).
    @ObservationIgnored public var onPresent: (@MainActor (NotificationTarget) -> Void)?
    /// Invoked when the active request is dropped by explicit Close or manual navigation so modules
    /// clear any request-owned selection immediately.
    @ObservationIgnored public var onCancel: (@MainActor (NotificationTarget) -> Void)?
    /// Returns true if an already-`.arriving` request now needs its destination screen opened
    /// (for example, a late chat whose summary just arrived while we still wait for an older event).
    @ObservationIgnored public var shouldPresentArriving: (@MainActor (NotificationTarget) -> Bool)?
    /// Reclassifies a Messages chat room into its real target (shared list, doc, feed, group, invite, or layer)
    /// before opening it through the owning module.
    @ObservationIgnored public var roomResolver: (@MainActor (NotificationTarget) async -> NotificationTarget?)?
    /// Looks up a module's opener (backed by `ModuleRegistry` or registered directly in tests).
    @ObservationIgnored public var registryOpener: (@MainActor (ModuleID) -> (any AlertOpening)?)?
    @ObservationIgnored private var openers: [ModuleID: any AlertOpening] = [:]
    @ObservationIgnored private var acceptsLegacyTargets = true
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var lastResult: AlertOpenResult?

    public init() {}

    /// Registers a module opener. Usually only needed in tests or for modules created outside `ModuleRegistry`.
    public func register(_ opener: any AlertOpening) {
        openers[opener.module] = opener
    }

    public func unregister(_ module: ModuleID) {
        openers[module] = nil
    }

    private func opener(for module: ModuleID) -> (any AlertOpening)? {
        openers[module] ?? registryOpener?(module)
    }

    private func accepts(_ request: Request) -> Bool {
        guard let owner else { return false }
        if let targetOwner = request.owner { return targetOwner == owner }
        return acceptsLegacyTargets
    }

    /// Binds the router once the signed-in account is known.
    /// Drops any request owned by a different account; keeps a matching one and resolves it immediately.
    public func activate(owner: String) {
        if self.owner != nil, self.owner != owner {
            reset()
        }
        self.owner = owner
        if let req = current {
            if !accepts(req) {
                current = nil
                activeTask?.cancel()
                activeTask = nil
            } else if req.state == .finding {
                startResolving(req.id)
            }
        }
    }

    /// Clears state on sign-out or account change. Pass `keepForOwner` during a same-account key change
    /// so the active tap survives while the account re-opens.
    public func reset(keepForOwner: String? = nil) {
        activeTask?.cancel()
        activeTask = nil
        owner = nil
        goneNotice = nil
        lastResult = nil
        openers.removeAll()
        if let keepForOwner, let req = current, req.owner == keepForOwner {
            current = Request(id: req.id, owner: req.owner, target: req.target, state: .finding)
        } else {
            current = nil
        }
        acceptsLegacyTargets = false
    }

    /// Starts opening `target`. Replaces any previous request immediately (newest tap wins).
    @discardableResult
    public func request(_ target: NotificationTarget) -> UUID {
        let resolvedOwner = target.owner ?? owner
        if let owner, let targetOwner = target.owner, targetOwner != owner {
            return UUID()
        }
        if target.owner == nil, !acceptsLegacyTargets {
            return UUID()
        }
        activeTask?.cancel()
        if let previous = current {
            onCancel?(previous.target)
        }
        let req = Request(id: UUID(), owner: resolvedOwner, target: target, state: .finding)
        current = req
        goneNotice = nil
        lastResult = nil
        if owner != nil {
            startResolving(req.id)
        }
        return req.id
    }

    /// Manual navigation (tapping a tile, Search, Home, back, choosing another chat/tab) drops any active alert request.
    public func navigateManually() {
        cancel()
    }

    /// Explicit Close on the "Still arriving" banner drops the request.
    public func close() {
        cancel()
    }

    /// One single cancellation path for manual navigation and explicit Close.
    public func cancel() {
        let cancelled = current?.target
        activeTask?.cancel()
        activeTask = nil
        current = nil
        if let cancelled { onCancel?(cancelled) }
    }

    /// Consumes `goneNotice` once so it is never shown twice.
    public func takeGoneNotice() -> String? {
        defer { goneNotice = nil }
        return goneNotice
    }

    /// Retries the active request when a module's data changes or a room syncs.
    /// Does nothing unless the request is currently `.finding` or `.arriving`.
    public func retry(module: ModuleID? = nil) async {
        if let activeTask { await activeTask.value }
        guard let req = current, req.state == .finding || req.state == .arriving else { return }
        if let module, req.target.module != module {
            let delegatedToMessages = module == .messages && req.target.module == .groups && req.target.kind == "part"
            let canReclassify = req.target.module == .messages && req.target.kind == "chat"
            guard delegatedToMessages || canReclassify else { return }
        }
        await resolve(req.id)
    }

    /// Resolves immediately for callers/tests that want to await the outcome directly.
    @discardableResult
    public func resolveNow() async -> AlertOpenResult? {
        if let activeTask {
            await activeTask.value
            if let lastResult { return lastResult }
        }
        guard let req = current, owner != nil, accepts(req) else { return lastResult }
        return await resolve(req.id)
    }

    private func startResolving(_ id: UUID) {
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.resolve(id)
            if self.current == nil || self.current?.id == id {
                self.activeTask = nil
            }
        }
    }

    @discardableResult
    private func resolve(_ id: UUID) async -> AlertOpenResult? {
        guard var req = current, req.id == id, owner != nil, accepts(req) else { return nil }

        // Step 1: Turn a Messages chat room that is actually a shared list, doc, feed, group,
        // invitation, or layer into its real module target before opening it the ordinary way.
        if req.target.module == .messages, req.target.kind == "chat", let roomResolver {
            if let reclassified = await roomResolver(req.target) {
                guard current?.id == id else { return nil }
                req.target = reclassified
                current?.target = reclassified
            }
            guard current?.id == id else { return nil }
        }

        // Group calendar reminders (`group:<layer>:<event>`) always route through Groups.
        // Matrix room IDs contain a server colon (`!room:server`), so split the trailing `:event` from the right.
        if req.target.module == .calendar, req.target.item.hasPrefix("group:") {
            let rest = req.target.item.dropFirst("group:".count)
            let layerID: String
            let eventPart: String?
            if let lastColon = rest.lastIndex(of: ":"), rest[..<lastColon].contains(":") {
                layerID = String(rest[..<lastColon])
                eventPart = String(rest[rest.index(after: lastColon)...])
            } else if !rest.hasPrefix("!"), let firstColon = rest.firstIndex(of: ":") {
                layerID = String(rest[..<firstColon])
                eventPart = String(rest[rest.index(after: firstColon)...])
            } else {
                layerID = String(rest)
                eventPart = nil
            }
            if !layerID.isEmpty {
                let groupTarget = NotificationTarget(
                    module: .groups, kind: "group", item: layerID,
                    owner: req.target.owner, event: eventPart
                )
                req.target = groupTarget
                current?.target = groupTarget
            }
        }

        guard let opener = opener(for: req.target.module) else {
            // Opener not registered yet (e.g. cold launch preparing models): stay `.finding`.
            current?.state = .finding
            return .notHere
        }

        let result = await opener.open(req.target, request: id)
        // Drop result if a newer tap, manual navigation, close, or account switch happened mid-await.
        guard current?.id == id else { return nil }

        switch result {
        case .opened:
            current?.state = .open
            lastResult = .opened
            onPresent?(req.target)
            current = nil
        case .notHere:
            let wasArriving = current?.state == .arriving
            current?.state = .arriving
            lastResult = .notHere
            if !wasArriving || (shouldPresentArriving?(req.target) ?? false) {
                onPresent?(req.target)
            }
        case .gone(let words):
            current?.state = .gone
            lastResult = .gone(words)
            goneNotice = words
            current = nil
        }
        return result
    }
}
