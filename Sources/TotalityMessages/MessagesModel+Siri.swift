import Foundation

/// Siri's "Send to a chat": a chat Siri can name, and sending one message after the person confirmed it.
public struct SiriChat: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
}

public enum SiriSendResult: Sendable, Equatable {
    case sent
    /// It may have gone: the server didn't answer in time.
    case unknown
    case failed(String)
}

extension MessagesModel {
    /// Joined chats you can post in, newest first. Requests and follow-only channels aren't offered.
    public var siriChats: [SiriChat] {
        chats.filter { !$0.isRequest && !$0.isChannel }
            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            .map { SiriChat(id: $0.id, title: $0.title) }
    }

    /// Sends `text` as one message. The chat's own draft is left alone.
    public func sendFromSiri(_ text: String, to chat: String) async -> SiriSendResult {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return .failed("There's nothing to send.") }
        guard siriChats.contains(where: { $0.id == chat }) else { return .failed("That chat isn't available.") }
        let model: ChatModel
        do {
            model = try await open(chat)
        } catch {
            return .failed(MessagesModel.describe(error))
        }
        defer { model.close() }
        switch await model.sendShareCard(words) {
        case .sent: return .sent
        case .unknown: return .unknown
        case .failed: return .failed(model.notice ?? "The message couldn't be sent.")
        }
    }
}
