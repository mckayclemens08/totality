import Foundation
import TotalityCore

/// How a send to several chats went: which got it, and why the others didn't.
public struct ShareResult: Equatable, Sendable {
    public var sent: [String] = []
    public var failed: [String: String] = [:]

    public init(sent: [String] = [], failed: [String: String] = [:]) {
        self.sent = sent
        self.failed = failed
    }

    public var allSent: Bool { failed.isEmpty }
}

/// State for one sheet, retained across retries and changes to the selection.
@MainActor
final class ShareDelivery {
    enum Part: Equatable {
        case item, note, complete, unconfirmedItem, unconfirmedNote
    }

    let request: ShareRequest
    let owner: String?
    var progress: [String: Part] = [:]
    var inFlight = false
    /// Who each chat was with when it was picked, kept across retries.
    var people: [String: String] = [:]

    init(request: ShareRequest, owner: String?) {
        self.request = request
        self.owner = owner
    }
}

public extension ChatSummary {
    /// The chat list's line for the last message: a shared item reads as "Shared a post", not its link.
    var lastLine: String? {
        lastMessage.map { line in
            let mine = "You: "
            if line.hasPrefix(mine), let shared = SharedContentLink.summary(of: String(line.dropFirst(mine.count))) { return mine + shared }
            return SharedContentLink.summary(of: line) ?? MentionText.plain(line)
        }
    }
}

extension MessagesModel {
    /// The chats a shared item can go to, newest first: people, groups and channels. Requests aren't in it.
    /// A channel is only a target when you can post there, which `postableChannels()` finds out.
    /// Someone you have two chats with is offered once, in one where they'd get it and nobody else would.
    public var shareTargets: [ChatSummary] { chats.oncePerPerson { !$0.isEmptied && !$0.isCrowded } }

    /// Which broadcast channels you own or help run, so the picker offers only those. A follower can't post.
    public func postableChannels() async -> Set<String> {
        guard let service else { return [] }
        var postable = Set<String>()
        for chat in chats where chat.isChannel {
            guard let channel = try? await service.openChat(chat.id) else { continue }
            if channel.channelAccess?.canPost == true { postable.insert(chat.id) }
            channel.close()
        }
        return postable
    }

    /// Sends a shared item followed by its optional note to each chat.
    public func share(_ request: ShareRequest, note: String, to chats: [String]) async -> ShareResult {
        await share(ShareDelivery(request: request, owner: service?.account), note: note, to: chats)
    }

    func share(_ delivery: ShareDelivery, note: String, to chats: [String],
               canDeliver: @MainActor () -> Bool = { true }) async -> ShareResult {
        var result = ShareResult()
        guard !delivery.inFlight else { return result }
        delivery.inFlight = true
        defer { delivery.inFlight = false }

        let targets = ShareLimits.limited(chats)
        let people = self.people(in: targets).merging(delivery.people) { _, picked in picked }
        guard let service, service.account == delivery.owner else {
            for chat in targets { result.failed[chat] = MessagesError.notSignedIn.message }
            return result
        }
        guard canDeliver(), !Task.isCancelled else {
            for chat in targets { result.failed[chat] = MessagesError.notSignedIn.message }
            return result
        }
        let blocked: Set<String>
        do {
            let ignored = if delivery.request.disclosure != nil { try await service.blocked() } else { [String]() }
            blocked = Set(ignored.map { $0.lowercased() })
        } catch {
            for chat in targets { result.failed[chat] = Self.describe(error) }
            return result
        }
        if let link = delivery.request.roomLink, targets.contains(where: { delivery.progress[$0, default: .item] == .item }) {
            let state = await sharedContent?.resolveRoom(link)
            guard case .live? = state else {
                for chat in targets { result.failed[chat] = "The shared \(link.kind.noun) couldn’t be opened." }
                return result
            }
        }

        var contents: Data?
        if let file = delivery.request.file, targets.contains(where: { delivery.progress[$0, default: .item] == .item }) {
            do {
                guard let source = readerAttachments else { throw ReaderAttachmentError.missing }
                contents = try await source.mailAttachment(file, maxBytes: ReaderAttachment.largest)
            } catch {
                let reason = error as? ReaderAttachmentError == .tooLarge ? "Chats take files up to 64 MB." : "The original couldn’t be read. Try again."
                for chat in targets { result.failed[chat] = reason }
                return result
            }
        }

        let note = ShareRequest.sentNote(note)
        for chat in targets {
            var part = delivery.progress[chat, default: .item]
            switch part {
            case .complete:
                result.sent.append(chat)
                continue
            case .unconfirmedItem, .unconfirmedNote:
                result.failed[chat] = Self.unconfirmedShare(part)
                continue
            case .item, .note:
                break
            }
            do {
                guard canShare(using: service, owner: await currentAccountForShare(), canDeliver: canDeliver) else {
                    throw MessagesError.notSignedIn
                }
                let channel = try await service.openChat(chat)
                defer { channel.close() }
                if let other = channel.otherPerson, blocked.contains(other.lowercased()) {
                    throw MessagesError.failed("This chat is blocked.")
                }
                try channel.requireOnlyThem(people[chat])
                if let access = channel.channelAccess, !access.canPost { throw MessagesError.failed(ChannelLabels.followerNote) }
                if part == .item {
                    guard canShare(using: service, owner: await currentAccountForShare(), canDeliver: canDeliver) else {
                        throw MessagesError.notSignedIn
                    }
                    if let file = delivery.request.file, let contents {
                        // An upload is confirmed by its message turning up in the chat, so the chat is watched.
                        await channel.observe(messages: { _ in }, typing: { _ in })
                        try await channel.upload(.file(contents, name: file.filename, mime: file.mimeType), uploadID: UUID(), replyingTo: nil) { _ in }
                    } else {
                        try await channel.sendSharedText(delivery.request.messageText)
                    }
                    part = .note
                    delivery.progress[chat] = part
                }
                if !note.isEmpty {
                    guard canShare(using: service, owner: await currentAccountForShare(), canDeliver: canDeliver) else {
                        throw MessagesError.notSignedIn
                    }
                    try await channel.sendSharedText(note)
                }
                delivery.progress[chat] = .complete
                result.sent.append(chat)
            } catch MessagesError.deliveryUnknown {
                let uncertain: ShareDelivery.Part = part == .item ? .unconfirmedItem : .unconfirmedNote
                delivery.progress[chat] = uncertain
                result.failed[chat] = Self.unconfirmedShare(uncertain)
            } catch {
                result.failed[chat] = part == .note
                    ? "Item queued. The note couldn’t be sent. \(Self.describe(error))"
                    : Self.describe(error)
            }
        }
        return result
    }

    private func canShare(using service: any MessagesService, owner: String?,
                          canDeliver: @MainActor () -> Bool) -> Bool {
        return owner == service.account && self.service === service && !Task.isCancelled && canDeliver()
    }

    private static func unconfirmedShare(_ part: ShareDelivery.Part) -> String {
        part == .unconfirmedNote
            ? "Item queued. The note’s delivery couldn’t be confirmed. Check the chat."
            : "Delivery couldn’t be confirmed. Check the chat."
    }
}

extension MessagesModel {
    /// Posts one approved line of text to a group channel, as the person. Throws when it didn't go.
    public func postApproved(_ text: String, to room: String) async throws {
        guard let service else { throw MessagesError.notSignedIn }
        let chat = try await service.openChat(room)
        defer { chat.close() }
        try await chat.send(text, replyingTo: nil)
    }
}

extension [ChatSummary] {
    /// One chat for each person, in the same order. Leaving a chat and starting over makes a second one with the
    /// same person: the newest one that suits stands for them, or the newest. Groups and channels are all kept.
    func oncePerPerson(where suits: (ChatSummary) -> Bool = { _ in true }) -> [ChatSummary] {
        var chosen: [String: ChatSummary] = [:]
        for chat in self where !chat.isGroup && !chat.isChannel && !chat.isRequest {
            guard let person = chat.otherPerson else { continue }
            if let known = chosen[person], suits(known) || !suits(chat) { continue }
            chosen[person] = chat
        }
        return filter { chat in
            guard let person = chat.otherPerson, let best = chosen[person], !chat.isGroup, !chat.isChannel, !chat.isRequest else { return true }
            return best.id == chat.id
        }
    }
}

extension MessagesModel {
    /// Who each chat was with when it was picked.
    func people(in chats: [String]) -> [String: String] {
        var people: [String: String] = [:]
        for chat in self.chats where !chat.isGroup && !chat.isChannel && chats.contains(chat.id) { people[chat.id] = chat.otherPerson }
        return people
    }
}

extension ChatChannel {
    /// What's sent from a list was offered under one person's name, so it doesn't go to anyone else.
    /// `person` is who the list named, so a chat that has since become someone else's gets nothing.
    func requireOnlyThem(_ person: String?) throws {
        guard knowsPeople else { throw MessagesError.failed("Couldn’t check who’s in this chat. Try again.") }
        if let person, otherPerson != person {
            throw MessagesError.failed("This chat isn’t with the person you picked any more. Open it to see who’s there.")
        }
        guard extraPeople.isEmpty else {
            throw MessagesError.failed("Someone else is in this chat too. Open it to see who, or choose another chat.")
        }
    }
}
