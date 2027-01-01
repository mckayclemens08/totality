import TotalityUI
import Foundation
import TotalityCore

/// One conversation kept on this phone, sealed with the rest of Ask's history.
struct AskThread: Identifiable, Equatable {
    /// The conversation; nil is the one from before threads.
    let conversation: UUID?
    let title: String
    let date: Date
    var id: String { conversation?.uuidString ?? "first" }
}

/// A deleted thread while Undo is there. It's already gone from what's saved.
struct AskDeletedThread: Equatable {
    let id = UUID()
    let title: String
    let messages: [AIMessage]
    let until: Date
}

/// A question Ask can offer, and the part of the app it needs.
struct AskSuggestion: Identifiable, Equatable {
    let title: String
    let question: String
    let module: ModuleID
    var id: String { title }
}

extension AIModel {
    static var undoSeconds: TimeInterval { NoticeDuration.undo }

    /// Newest first.
    var threads: [AskThread] {
        Dictionary(grouping: messages, by: \.conversationID).compactMap { conversation, messages in
            guard let first = messages.first(where: { $0.role == .user }) ?? messages.first,
                  let last = messages.map(\.date).max() else { return nil }
            let words = first.text.isEmpty ? first.proposal?.title ?? "Ask" : first.text
            return AskThread(conversation: conversation, title: words, date: last)
        }
        .sorted { $0.date > $1.date }
    }

    /// False while something in it is still going out, which has to be able to say how it went.
    @discardableResult
    func deleteThread(_ conversation: UUID?) async -> Bool {
        let gone = messages.filter { $0.conversationID == conversation }
        guard !gone.isEmpty, !gone.contains(where: { $0.proposal?.isSending == true }) else { return false }
        if phase == .thinking, turnConversation == conversation { stopThinking() }
        // What the stop left behind goes too.
        let all = messages.filter { $0.conversationID == conversation }
        let title = threads.first { $0.conversation == conversation }?.title ?? "thread"
        let deleted = AskDeletedThread(title: title, messages: all, until: now().addingTimeInterval(Self.undoSeconds))
        deletedThread = deleted
        messages.removeAll { $0.conversationID == conversation }
        await persistMessages()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            self?.forgetDeleted(deleted.id)
        }
        return true
    }

    func forgetDeleted(_ id: UUID) {
        if deletedThread?.id == id { deletedThread = nil }
    }

    func undoThreadDelete() async {
        guard let deleted = deletedThread, now() <= deleted.until else { return }
        deletedThread = nil
        messages = (messages + deleted.messages).enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
        await persistMessages()
    }

    /// Up to three, from what Ask may read right now. Read on this phone, never sent, and no model is woken.
    func suggestions() async -> [AskSuggestion] {
        guard let bridge, phase == .ready || phase == .thinking else { return [] }
        var result: [AskSuggestion] = []
        func items(_ module: ModuleID) async -> [AIContextItem] {
            guard grantedReadModules.contains(module), let grant = grants[module] else { return [] }
            let found = (try? await bridge.fetchItems(for: module, limit: 10,
                                                     access: AIReadAccess(grant: grant, mailGrant: grants[.mail], question: ""))) ?? []
            // Access may have gone while it was read.
            guard grantedReadModules.contains(module) else { return [] }
            let usable = found.filter { $0.module == module && $0.isEphemeral != true }
            if !usable.isEmpty, suggestedReads.insert(module).inserted {
                await recordRead(for: module, items: usable, at: now())
            }
            return usable
        }
        let calendar = Calendar.current
        let today = await items(.calendar).first { $0.date.map { calendar.isDate($0, inSameDayAs: now()) } == true }
        if today != nil {
            result.append(AskSuggestion(title: "What’s my day?", question: "What’s my day?", module: .calendar))
        } else if await !items(.tasks).isEmpty {
            result.append(AskSuggestion(title: "What’s my day?", question: "What’s my day?", module: .tasks))
        }
        if grantedProposeModules.contains(.messages), let chat = await items(.messages).first,
           let name = chat.title.split(separator: " ").first {
            result.append(AskSuggestion(title: "Reply to \(name)", question: "Reply to \(chat.title)", module: .messages))
        }
        if let item = await items(.reader).first {
            result.append(AskSuggestion(title: "Find \(item.title)", question: "Find \(item.title)", module: .reader))
        }
        return Array(result.prefix(3))
    }
}
