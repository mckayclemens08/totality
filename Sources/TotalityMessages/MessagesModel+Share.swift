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

    init(request: ShareRequest, owner: String?) {
        self.request = request
        self.owner = owner
    }
}

public extension ChatSummary {
    /// The chat list's line for the last message: a shared item reads as "Shared a post", not its link.
    var lastLine: String? { lastMessage.map { SharedContentLink.summary(of: $0) ?? MentionText.plain($0) } }
}

extension MessagesModel {
    /// The chats a shared item can go to, newest first: people, groups and channels. Requests aren't in it.
    /// A channel is only a target when you can post there, which `postableChannels()` finds out.
    public var shareTargets: [ChatSummary] { chats }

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
                if let access = channel.channelAccess, !access.canPost { throw MessagesError.failed(ChannelLabels.followerNote) }
                if part == .item {
                    guard canShare(using: service, owner: await currentAccountForShare(), canDeliver: canDeliver) else {
                        throw MessagesError.notSignedIn
                    }
                    try await channel.sendSharedText(delivery.request.messageText)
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
