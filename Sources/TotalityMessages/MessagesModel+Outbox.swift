import Foundation
import TotalityCore

/// A chat open on this iPhone, held weakly: the Outbox lists what it has waiting.
struct LiveChat {
    weak var model: ChatModel?
}

struct LocalPost: Codable, Sendable {
    var id = UUID()
    let room: String
    let thread: String?
    let title: String
    let text: String
    let draft: String
    let reply: String?
    var failed = false

    var key: String { room + "|local:" + id.uuidString }
}

extension MessagesModel: OutboxSource {
    func savePosts(_ posts: [LocalPost]) throws {
        guard let store = service?.composerStore else { throw MessagesError.offline }
        try store.write(posts.isEmpty ? nil : JSONEncoder().encode(posts), as: "outbox")
        localPosts = posts
        defaults.removeObject(forKey: Self.sentKey)
    }

    /// The IDs of posts that were sent while the saved queue couldn't be written, as on a locked phone. Only
    /// the random IDs are kept, never a message.
    private static let sentKey = "messages.outbox.sent"

    private func noteSent(_ id: UUID) {
        defaults.set((defaults.stringArray(forKey: Self.sentKey) ?? []) + [id.uuidString], forKey: Self.sentKey)
    }

    /// The saved queue, without anything that already went.
    func readPosts(from store: ComposerStore) -> [LocalPost] {
        guard let bytes = try? store.read("outbox"),
              let posts = try? JSONDecoder().decode([LocalPost].self, from: bytes) else { return [] }
        let sent = Set(defaults.stringArray(forKey: Self.sentKey) ?? [])
        return posts.filter { !sent.contains($0.id.uuidString) }
    }

    public func drainPosts() async {
        guard !drainingPosts, phase == .ready, let service else { return }
        let session = generation
        drainingPosts = true
        defer { if generation == session { drainingPosts = false } }
        while generation == session, connection == .online, !Outbox.shared.isOffline, let post = localPosts.first(where: { !$0.failed }) {
            do {
                let channel = try await service.openChat(post.room)
                defer { channel.close() }
                let destination: any ChatChannel
                if let thread = post.thread { destination = try await channel.openThread(root: thread) }
                else { destination = channel }
                defer { if post.thread != nil { destination.close() } }
                guard session == generation, connection == .online, !Outbox.shared.isOffline else { return }
                guard localPosts.contains(where: { $0.id == post.id }) else { continue }
                guard destination.channelAccess?.canPost != false else { throw MessagesError.failed(ChannelLabels.followerNote) }
                // The words stay saved here until the chat has taken them, so quitting now can't lose them.
                sendingPost = post.id
                defer { sendingPost = nil }
                try await destination.send(post.text, replyingTo: post.reply)
                guard session == generation else { return }
                do { try savePosts(localPosts.filter { $0.id != post.id }) } catch {
                    // It was sent. A saved copy that couldn't be cleared never goes again, even after a relaunch.
                    noteSent(post.id)
                    localPosts.removeAll { $0.id == post.id }
                }
            } catch {
                guard session == generation else { return }
                guard localPosts.contains(where: { $0.id == post.id }) else { continue }
                var failed = post
                failed.failed = true
                do { try savePosts(localPosts.filter { $0.id != post.id } + [failed]) }
                catch { notice = "Couldn’t save the queued message."; return }
            }
        }
    }

    /// Starts listing a chat's unsent messages in the Outbox. One model per chat: the newest wins. When the
    /// chat closes, what it still had unsent stays listed, to open again.
    func follow(_ chat: ChatModel) {
        let id = chat.chatID
        liveChats.removeAll { $0.model == nil || $0.model?.chatID == id }
        liveChats.append(LiveChat(model: chat))
        observeTimeline(chat)
        chat.onThreadOpened = { [weak self] thread in
            self?.trackThread(thread)
        }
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
        let queued = localPosts.map { post in
            OutboxItem(id: post.key, module: .messages, title: String(post.draft.prefix(80)),
                       detail: "Messages · " + post.title, state: post.failed ? .failed : .waiting,
                       canRetry: post.failed, canCancel: post.id != sendingPost, place: post.title, keepsDraft: true)
        }
        return (queued + live + parked).filter { seen.insert($0.id).inserted }
    }

    public func retryOutbox(_ id: String) async {
        if let index = localPosts.firstIndex(where: { $0.key == id && $0.failed }) {
            var posts = localPosts
            posts[index].failed = false
            do { try savePosts(posts); await drainPosts() }
            catch { notice = "Couldn’t retry the message." }
            return
        }
        guard let (chat, message) = chatAndMessage(id) else { return }
        await chat.retry(message)
    }

    /// Takes a failed message out and puts its words back in the chat's draft, so nothing is lost.
    public func cancelOutbox(_ id: String) async {
        if let post = localPosts.first(where: { $0.key == id }), post.id != sendingPost, let store = service?.composerStore {
            do {
                let drafts = store.scoped(room: post.room, thread: post.thread)
                let old = try drafts.read("text").map { String(decoding: $0, as: UTF8.self) } ?? ""
                let restored = old.isEmpty ? post.draft : old + "\n" + post.draft
                try drafts.write(Data(restored.utf8), as: "text")
                try savePosts(localPosts.filter { $0.id != post.id })
                liveChats.compactMap(\.model).first { $0.chatID == post.room && $0.threadRoot == post.thread }?.draft = restored
            } catch { notice = "Couldn’t cancel the queued message." }
            return
        }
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
