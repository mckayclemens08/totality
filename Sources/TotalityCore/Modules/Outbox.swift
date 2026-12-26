import Foundation
import Network
import Observation

/// Something made on this iPhone that hasn't reached anyone yet, or an offline edit that needs a choice.
public struct OutboxItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Queued; it goes when the connection does.
        case waiting
        /// It didn't go. Retry may work.
        case failed
        /// Two versions to choose between.
        case needsReview
    }

    public let id: String
    public let module: ModuleID
    public let title: String
    /// Where it's going or what it is: "Messages · Jordan Lee".
    public let detail: String
    public let state: State
    public let canRetry: Bool
    public let canCancel: Bool
    /// Who would see it, for "No one in … will see it": a chat's name.
    public let place: String
    /// Whether cancelling puts its words back in a draft.
    public let keepsDraft: Bool

    public init(id: String, module: ModuleID, title: String, detail: String, state: State, canRetry: Bool = false,
                canCancel: Bool = false, place: String = "", keepsDraft: Bool = false) {
        self.id = id
        self.module = module
        self.title = title
        self.detail = detail
        self.state = state
        self.canRetry = canRetry
        self.canCancel = canCancel
        self.place = place
        self.keepsDraft = keepsDraft
    }
}

/// A module that can have things waiting to send. Its items are read on the main actor, so the Outbox
/// screen follows them as they change.
@MainActor
public protocol OutboxSource: AnyObject {
    var outboxItems: [OutboxItem] { get }
    func retryOutbox(_ id: String) async
    /// Stops it going. What was written is kept as a private draft (owner default, app-wide screen 14).
    func cancelOutbox(_ id: String) async
    /// Opens the item where its choice is made. Returns false when it can't.
    func reviewOutbox(_ id: String) -> Bool
}

/// Every module's waiting items, and whether this iPhone is online, for the banner and the Outbox screen.
@MainActor
@Observable
public final class Outbox {
    public static let shared = Outbox()

    @ObservationIgnored private var sources: [ModuleID: any OutboxSource] = [:]
    /// Bumped when a source comes or goes, so views reading `items` follow the change.
    private var revision = 0
    public private(set) var isOffline = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    /// Opens a module after its item asked to be reviewed there.
    @ObservationIgnored public var onReview: ((ModuleID) -> Void)?

    public init() {}

    public func register(_ source: any OutboxSource, for module: ModuleID) {
        sources[module] = source
        revision += 1
    }

    public func unregister(_ module: ModuleID) {
        guard sources.removeValue(forKey: module) != nil else { return }
        revision += 1
    }

    /// Signing out: nothing of the account stays listed.
    public func reset() {
        sources = [:]
        revision += 1
    }

    public var items: [OutboxItem] {
        _ = revision
        let order: [OutboxItem.State: Int] = [.failed: 0, .needsReview: 1, .waiting: 2]
        return sources.values.flatMap(\.outboxItems)
            .sorted { (order[$0.state] ?? 3, $0.module.rawValue) < (order[$1.state] ?? 3, $1.module.rawValue) }
    }

    /// Items still to send, for "3 waiting to send".
    public var waitingCount: Int { items.filter { $0.state != .needsReview }.count }

    /// Items that actually need the person's attention (failed or needs review).
    /// Ordinary offline waiting shows a small clock on the item itself, never a banner (OUT-01).
    public var needsAttentionCount: Int { items.filter { $0.state != .waiting }.count }

    public func retry(_ item: OutboxItem) async { await sources[item.module]?.retryOutbox(item.id) }
    public func cancel(_ item: OutboxItem) async { await sources[item.module]?.cancelOutbox(item.id) }

    public func review(_ item: OutboxItem) {
        guard sources[item.module]?.reviewOutbox(item.id) == true else { return }
        onReview?(item.module)
    }

    /// Follows the network so the banner can say Offline. Nothing about the connection leaves the device.
    public func startWatchingNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor in self?.isOffline = offline }
        }
        monitor.start(queue: DispatchQueue(label: "app.totality.outbox.network"))
        self.monitor = monitor
    }

    /// For tests and previews.
    public func setOffline(_ offline: Bool) { isOffline = offline }
}

extension OutboxItem.State: Hashable {}
