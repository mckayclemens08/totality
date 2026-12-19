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

extension MessagesModel {
    /// Never open a room or advance a receipt for a read. Use only the current connection's visible history.
    public func recentForAsk(_ chat: ChatSummary) -> [ChatMessage] {
        guard phase == .ready, !chat.isRequest, chats.contains(where: { $0.id == chat.id }),
              let model = liveChats.compactMap(\.model).first(where: {
                  $0.chatID == chat.id && $0.connectionGeneration == generation
              }) else { return [] }
        return Self.askText(model.messages, unread: chat.unread)
    }

    static func askText(_ messages: [ChatMessage], unread: Int) -> [ChatMessage] {
        Array(messages.lazy.filter { !$0.viewOnce && !$0.isOnceNotice && $0.decrypted && $0.copyableText != nil }
            .suffix(min(50, max(12, unread))))
    }
}
