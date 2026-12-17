import Foundation

public struct ChannelThreadPage: Sendable {
    public let roots: [ChatMessage]
    public let more: (@Sendable () async throws -> ChannelThreadPage)?

    public init(roots: [ChatMessage], more: (@Sendable () async throws -> ChannelThreadPage)? = nil) {
        self.roots = roots
        self.more = more
    }
}

public struct ThreadActivity: Equatable, Sendable {
    public let count: Int
    public let latest: Date?

    public init(count: Int, latest: Date?) {
        self.count = count
        self.latest = latest
    }

    var label: String { count == 1 ? "1 reply" : "\(count) replies" }
}

enum ChannelThreads {
    /// Keep the SDK order of replies, including pending local echoes.
    static func focused(_ messages: [ChatMessage], root: String) -> [ChatMessage] {
        let replies = messages.filter {
            let pending = $0.isOwn && $0.state == .sending && $0.matrixEventID == nil && $0.threadRoot == nil
            return $0.matrixEventID != root && ($0.threadRoot == root || pending)
        }
        guard let original = messages.first(where: { $0.matrixEventID == root }) else { return replies }
        return [original] + replies
    }

    /// A bundled summary covers replies outside the loaded window too. Never
    /// add the local window to that count, since the two sets overlap.
    static func transcript(_ messages: [ChatMessage]) -> [ChatMessage] {
        var replies = [String: [String: Date]]()
        for message in messages where message.kind != .deleted && message.state == .sent {
            if let root = message.threadRoot, let event = message.matrixEventID {
                replies[root, default: [:]][event] = message.time
            }
        }
        return messages.compactMap { message in
            guard message.threadRoot == nil else { return nil }
            var root = message
            guard root.canPin, let id = root.matrixEventID else {
                root.threadActivity = nil
                return root
            }
            if let local = replies[id] {
                let latest = [local.values.max(), root.threadActivity?.latest].compactMap { $0 }.max()
                root.threadActivity = ThreadActivity(count: max(local.count, root.threadActivity?.count ?? 0), latest: latest)
            }
            return root
        }
    }

    static func list(_ messages: [ChatMessage], additional: [ChatMessage]) -> [ChatMessage] {
        var roots = [String: ChatMessage]()
        for root in additional + messages {
            guard let id = root.matrixEventID, root.threadRoot == nil else { continue }
            guard root.canPin else { roots[id] = nil; continue }
            var live = root
            if let prior = roots[id]?.threadActivity {
                if let current = live.threadActivity {
                    live.threadActivity = ThreadActivity(
                        count: max(current.count, prior.count),
                        latest: [current.latest, prior.latest].compactMap { $0 }.max()
                    )
                } else {
                    live.threadActivity = prior
                }
            }
            roots[id] = live
        }
        return roots.values.filter { ($0.threadActivity?.count ?? 0) > 0 }.sorted {
            let lhs = $0.threadActivity?.latest ?? $0.time
            let rhs = $1.threadActivity?.latest ?? $1.time
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
    }
}
