import Foundation
import TotalityCore

extension MessagesModel {
    public enum AskSend: Equatable, Sendable {
        case sent
        /// There's no connection, so it waits in the Outbox like one written in the chat.
        case queued
        /// It may have gone, so it must not be sent again.
        case mayHaveSent
        case failed(String)
    }

    /// The sender's words for a delivery that couldn't be confirmed.
    public static var unconfirmedSend: String { MessagesError.deliveryUnknown.message }

    /// Sends one text message that the person approved in Ask Totality, to a chat they already have.
    /// It's end-to-end encrypted like any message.
    public func sendForAsk(_ text: String, to chatID: String) async -> AskSend {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failed("The message is empty.") }
        guard let service, let chat = chats.first(where: { $0.id == chatID && !$0.isRequest }) else {
            return .failed("That chat isn’t available right now.")
        }
        do {
            if !isOnline {
                try savePosts(localPosts + [LocalPost(room: chatID, thread: nil, title: chat.title,
                                                      text: text, draft: text, reply: nil)])
                return .queued
            }
            let channel = try await service.openChat(chatID)
            defer { channel.close() }
            if let access = channel.channelAccess, !access.canPost { return .failed(ChannelLabels.followerNote) }
            try await channel.send(text, replyingTo: nil)
            return .sent
        } catch MessagesError.deliveryUnknown {
            return .mayHaveSent
        } catch {
            return .failed(Self.describe(error))
        }
    }
}

extension MessagesModel {
    /// Never open a room or advance a receipt for a read. Use only the current connection's visible history.
    public func recentForAsk(_ chat: ChatSummary, unreadOnly: Bool = false) -> [ChatMessage] {
        guard phase == .ready, !chat.isRequest, chats.contains(where: { $0.id == chat.id }),
              let model = liveChats.compactMap(\.model).first(where: {
                  $0.chatID == chat.id && $0.connectionGeneration == self.generation
              }) else { return [] }
        return Self.askText(model.messages, unread: chat.unread, unreadOnly: unreadOnly)
    }

    public static func askPreview(_ chat: ChatSummary) -> String? {
        guard chat.lastOnce == nil, let body = chat.lastMessage,
              SharedContentLink.parse(body)?.roomLink == nil else { return nil }
        return body
    }

    static func askText(_ messages: [ChatMessage], unread: Int, unreadOnly: Bool = false) -> [ChatMessage] {
        guard !unreadOnly || unread > 0 else { return [] }
        let exchange = unreadOnly ? Array(messages.filter { !$0.isOwn }.suffix(unread)) : messages
        return Array(exchange.lazy.filter {
            $0.kind != .deleted && !$0.viewOnce && !$0.onceGone && !$0.isSavedOnce && !$0.isOnceNotice
                && $0.decrypted && $0.copyableText != nil && SharedContentLink.parse($0.body)?.roomLink == nil
        }.suffix(min(50, max(12, unread))))
    }
}
