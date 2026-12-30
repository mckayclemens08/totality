import Foundation

/// A relay a call may go through when two phones can't reach each other directly.
public struct CallRelay: Sendable, Equatable {
    public let urls: [String]
    public let username: String?
    public let credential: String?

    public init(urls: [String], username: String?, credential: String?) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }
}

/// The short-lived pass for the relays. It's asked for the moment a call is dialed or rings, so the server has all
/// of the ringing to reply in, and kept for the next call until shortly before it runs out. In memory only: nothing
/// here is ever written down, and it goes with the account.
@MainActor
public final class RelayPasses {
    public struct Pass: Sendable, Equatable {
        public let relays: [CallRelay]
        public let expires: Date

        public init(relays: [CallRelay], expires: Date) {
            self.relays = relays
            self.expires = expires
        }
    }

    /// A relayed call ends when its pass does, so one with less than this left isn't used for a new call. A pass
    /// that never lasted long is good for half its time.
    public static let leastLeft: TimeInterval = 30 * 60

    private var held: (account: String, pass: Pass, came: Date)?
    private var asking: (account: String, id: UUID, reply: Task<Pass?, Never>)?
    private let now: () -> Date

    public init(now: @escaping () -> Date = { Date() }) { self.now = now }

    private func current(_ account: String) -> Pass? {
        guard let held, held.account == account else { return nil }
        let least = min(Self.leastLeft, held.pass.expires.timeIntervalSince(held.came) / 2)
        guard held.pass.expires.timeIntervalSince(now()) >= least else { return nil }
        return held.pass
    }

    /// Asks unless a good pass is here or one is already on its way.
    public func ask(for account: String, _ fetch: @escaping @Sendable () async -> Pass?) {
        guard current(account) == nil, asking?.account != account else { return }
        asking?.reply.cancel()
        let id = UUID(), reply = Task { await fetch() }
        asking = (account, id, reply)
        Task {
            let pass = await reply.value
            // Signed out, or another account asked since: this one isn't theirs.
            guard asking?.id == id else { return }
            asking = nil
            if let pass, !pass.relays.isEmpty { held = (account, pass, now()) }
        }
    }

    /// What's here, waiting up to `limit` for a reply that's on its way. A later reply is still kept for next time.
    public func relays(for account: String, within limit: Duration) async -> [CallRelay] {
        if let pass = current(account) { return pass.relays }
        guard let asking, asking.account == account else { return [] }
        let (stream, sink) = AsyncStream<[CallRelay]>.makeStream()
        let timeout = Task {
            do { try await Task.sleep(for: limit) } catch { return }
            sink.finish()
        }
        Task {
            sink.yield(await asking.reply.value?.relays ?? [])
            sink.finish()
        }
        defer { timeout.cancel(); sink.finish() }
        for await relays in stream { return relays }
        return []
    }

    public func forget() {
        asking?.reply.cancel()
        asking = nil
        held = nil
    }
}
