import Foundation

/// Only the encrypted body identifies the target. The transport can suppress
/// control messages even when the body is malformed or from a non-manager.
public struct ChannelPins: Sendable {
    public static let messageType = "app.totality.pin.v1"
    /// Ordinary chats show at most three pins in one line (MSG-14).
    public static let maxChatPins = 3
    public static func isControl(_ type: String) -> Bool { type == messageType }

    private struct Change: Codable {
        let v: Int
        let pin: String?
        let unpin: String?
    }

    public static func body(target: String, pinned: Bool) throws -> String {
        let change = Change(v: 1, pin: pinned ? target : nil, unpin: pinned ? nil : target)
        return String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
    }

    public enum Event: Sendable {
        case levels([String: Int])
        case change(sender: String, body: String)
    }

    public let targets: [String]
    public let canManage: Bool

    /// Server order, oldest first. Never project today's grants onto older events.
    public init(events: [Event], creators: Set<String>, manageLevel: Int, canManage: Bool,
                ordinaryChat: Bool = false) {
        self.canManage = canManage
        var levels = [String: Int]()
        var positions = [String: Int]()
        for (index, event) in events.enumerated() {
            switch event {
            case .levels(let next):
                levels = next
            case .change(let sender, let body):
                guard creators.contains(sender) || (levels[sender] ?? 0) >= manageLevel,
                      let change = try? JSONDecoder().decode(Change.self, from: Data(body.utf8)),
                      change.v == 1, (change.pin == nil) != (change.unpin == nil),
                      let target = change.pin ?? change.unpin, target.hasPrefix("$"), target.count > 1 else { continue }
                positions[target] = change.pin == nil ? nil : index
                // Replay the limit in server order, including concurrent changes
                // from different phones. Removing a newer pin cannot revive an eviction.
                if ordinaryChat, positions.count > Self.maxChatPins,
                   let oldest = positions.min(by: { $0.value < $1.value })?.key {
                    positions.removeValue(forKey: oldest)
                }
            }
        }
        targets = positions.sorted { $0.value > $1.value }.map(\.key)
    }

    func visible(in messages: [ChatMessage], limit: Int? = nil) -> [ChatMessage] {
        var byID = [String: ChatMessage]()
        for message in messages where message.canPin {
            if let id = message.matrixEventID { byID[id] = message }
        }
        let resolved = targets.compactMap { byID[$0] }
        if let limit { return Array(resolved.prefix(limit)) }
        return resolved
    }
}

extension ChatMessage {
    var canPin: Bool {
        matrixEventID?.hasPrefix("$") == true && state == .sent && decrypted && kind != .deleted
            && !viewOnce && !onceGone && !isOnceNotice
    }
}
