import Foundation

extension MessagesModel {
    /// Sends one text message that the person approved in Ask Totality, to a chat they already have.
    /// Returns nil when it was queued, or what went wrong. It's end-to-end encrypted like any message.
    public func sendForAsk(_ text: String, to chatID: String) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "The message is empty." }
        guard let service, chats.contains(where: { $0.id == chatID && !$0.isRequest }) else {
            return "That chat isn’t available right now."
        }
        do {
            let channel = try await service.openChat(chatID)
            defer { channel.close() }
            if let access = channel.channelAccess, !access.canPost { return ChannelLabels.followerNote }
            try await channel.send(text, replyingTo: nil)
            return nil
        } catch {
            return Self.describe(error)
        }
    }
}
