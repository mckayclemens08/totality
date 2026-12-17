import Foundation
import TotalityCore

/// A chat open on this iPhone, held weakly: the Outbox lists what it has waiting, and lets go when it closes.
struct LiveChat {
    weak var model: ChatModel?
}

extension MessagesModel: OutboxSource {
    /// Starts listing a chat's unsent messages in the Outbox while it's open.
    func follow(_ chat: ChatModel) {
        liveChats.removeAll { $0.model == nil || $0.model === chat }
        liveChats.append(LiveChat(model: chat))
    }

    private func chatAndMessage(_ id: String) -> (ChatModel, ChatMessage)? {
        for live in liveChats {
            guard let chat = live.model, id.hasPrefix(chat.chatID + "|") else { continue }
            let messageID = String(id.dropFirst(chat.chatID.count + 1))
            if let message = chat.messages.first(where: { $0.id == messageID }) { return (chat, message) }
        }
        return nil
    }

    public var outboxItems: [OutboxItem] {
        liveChats.compactMap(\.model).flatMap { chat in
            chat.messages.compactMap { message -> OutboxItem? in
                guard message.isOwn, message.kind != .deleted else { return nil }
                let state: OutboxItem.State
                var canRetry = false
                switch message.state {
                case .sent: return nil
                case .sending: state = .waiting
                case .failed(let retry):
                    state = .failed
                    canRetry = retry
                }
                let words = message.body.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = message.kind == .text && message.decrypted && !words.isEmpty
                    ? String(MentionText.plain(words).prefix(80)) : (message.attachmentName ?? "Attachment")
                return OutboxItem(
                    id: chat.chatID + "|" + message.id, module: .messages, title: title,
                    detail: "Messages · " + chat.title, state: state, canRetry: canRetry, canCancel: message.canDelete
                )
            }
        }
    }

    public func retryOutbox(_ id: String) async {
        guard let (chat, message) = chatAndMessage(id) else { return }
        await chat.retry(message)
    }

    /// Takes it out of the send queue and puts its words back in the chat's draft, so nothing is lost.
    public func cancelOutbox(_ id: String) async {
        guard let (chat, message) = chatAndMessage(id), message.canDelete, message.state != .sent else { return }
        let words = message.kind == .text && message.decrypted ? message.body : ""
        await chat.delete(message)
        guard !words.isEmpty, !chat.messages.contains(where: { $0.id == message.id }) else { return }
        chat.draft = chat.draft.isEmpty ? words : chat.draft + "\n" + words
    }

    public func reviewOutbox(_ id: String) -> Bool {
        guard let (chat, _) = chatAndMessage(id) else { return false }
        requestedChat = chat.chatID
        return true
    }
}
