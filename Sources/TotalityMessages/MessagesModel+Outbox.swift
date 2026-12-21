import Foundation
import TotalityCore

/// A chat open on this iPhone, held weakly: the Outbox lists what it has waiting.
struct LiveChat {
    weak var model: ChatModel?
}

extension MessagesModel: OutboxSource {
    /// Starts listing a chat's unsent messages in the Outbox. One model per chat: the newest wins. When the
    /// chat closes, what it still had unsent stays listed, to open again.
    func follow(_ chat: ChatModel) {
        let id = chat.chatID
        liveChats.removeAll { $0.model == nil || $0.model?.chatID == id }
        liveChats.append(LiveChat(model: chat))
        parkedOutbox[id] = nil
        chat.onClosing = { [weak self, weak chat] in
            guard let self, let chat else { return }
            liveChats.removeAll { $0.model === chat }
            let left = Self.unsent(in: chat, live: false)
            parkedOutbox[id] = left.isEmpty ? nil : left
        }
    }

    static func unsent(in chat: ChatModel, live: Bool) -> [OutboxItem] {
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
            let isText = message.kind == .text && message.decrypted && !words.isEmpty
            let title = isText ? String(MentionText.plain(words).prefix(80)) : (message.attachmentName ?? "Attachment")
            // Decision A8 (X38): a queued post can be cancelled while still waiting on this phone.
            // Matrix's `.sending` state may already be in flight to the server, so only stopped/local items cancel.
            let canCancel = live && message.canDelete && Self.canCancelQueued(
                state: state, onServer: state == .waiting, canDelete: message.canDelete
            )
            return OutboxItem(
                id: chat.chatID + "|" + message.id, module: .messages, title: title,
                detail: "Messages · " + chat.title, state: state,
                canRetry: live && canRetry, canCancel: canCancel,
                place: chat.title, keepsDraft: isText
            )
        }
    }

    /// Decision A8 (X38): cancel into a private draft only before the server receives the post.
    public static func canCancelQueued(state: OutboxItem.State, onServer: Bool, canDelete: Bool) -> Bool {
        guard canDelete, !onServer else { return false }
        return state == .waiting || state == .failed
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
        var seen = Set<String>()
        let live = liveChats.compactMap(\.model).flatMap { Self.unsent(in: $0, live: true) }
        let parked = parkedOutbox.keys.sorted().flatMap { parkedOutbox[$0] ?? [] }
        return (live + parked).filter { seen.insert($0.id).inserted }
    }

    public func retryOutbox(_ id: String) async {
        guard let (chat, message) = chatAndMessage(id) else { return }
        await chat.retry(message)
    }

    /// Takes a failed message out and puts its words back in the chat's draft, so nothing is lost.
    public func cancelOutbox(_ id: String) async {
        guard let (chat, message) = chatAndMessage(id), message.canDelete, case .failed = message.state else { return }
        let words = message.kind == .text && message.decrypted ? message.body : ""
        await chat.delete(message)
        guard !words.isEmpty, !chat.messages.contains(where: { $0.id == message.id }) else { return }
        chat.draft = chat.draft.isEmpty ? words : chat.draft + "\n" + words
    }

    /// Opens the chat, where a message left from a closed chat can be retried.
    public func reviewOutbox(_ id: String) -> Bool {
        guard let chatID = id.split(separator: "|", maxSplits: 1).first.map(String.init), !chatID.isEmpty else { return false }
        requestedChat = chatID
        return true
    }
}
