#if os(iOS)
import AppIntents
import Foundation
import TotalityMessages

/// Where Siri finds Messages. Set once the app has made its models.
@MainActor
enum SiriMessages {
    static weak var model: MessagesModel?

    /// Waits a few seconds for Messages to connect, as it does when Siri opens the app.
    static func ready() async -> MessagesModel? {
        for _ in 0..<20 {
            if let model, model.phase == .ready { return model }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}

struct ChatEntity: AppEntity {
    let id: String
    let title: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
    static let defaultQuery = ChatQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct ChatQuery: EntityStringQuery {
    @MainActor
    private func all() async -> [ChatEntity] {
        (await SiriMessages.ready())?.siriChats.map { ChatEntity(id: $0.id, title: $0.title) } ?? []
    }

    func entities(for identifiers: [String]) async throws -> [ChatEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ChatEntity] {
        await all().filter { $0.title.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [ChatEntity] { await all() }
}

/// "Send to a chat" (mockup screen 20). Nothing is sent until you confirm the message and the chat.
struct SendToChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Send to a chat"
    static let openAppWhenRun = true

    @Parameter(title: "Message", requestValueDialog: "What should I send?")
    var message: String

    @Parameter(title: "Chat", requestValueDialog: "Which chat?")
    var chat: ChatEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$chat)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let messages = await SiriMessages.ready() else {
            return .result(dialog: "Messages isn't connected. Open Totality and try again.")
        }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .result(dialog: "There's nothing to send.") }
        try await requestConfirmation(
            result: .result(dialog: "Send “\(text)” to \(chat.title)?"),
            confirmationActionName: .send
        )
        switch await messages.sendFromSiri(text, to: chat.id) {
        case .sent: return .result(dialog: "Sent to \(chat.title).")
        case .unknown: return .result(dialog: "It may not have gone. Check the chat in Totality.")
        case .failed(let reason): return .result(dialog: "\(reason)")
        }
    }
}

struct TotalityShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendToChatIntent(),
            phrases: ["Send a message with \(.applicationName)", "Send to a chat in \(.applicationName)"],
            shortTitle: "Send to a chat",
            systemImageName: "paperplane"
        )
    }
}
#endif
