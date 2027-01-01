#if DEBUG
import SwiftUI
import TotalityCore

/// Made-up threads for pictures. They're only drawn: nothing is read, saved or run.
extension AIHomeView {
    @MainActor static var sampleThread: [AIMessage]?

    @MainActor public static func useDebugSample(page: String?, now: Date = Date()) {
        sampleThread = switch page {
        case "ask-do": sampleDo(now: now)
        case "ask-all": sampleAll(now: now)
        default: nil
        }
    }

    private static func card(_ proposal: AIProposedAction) -> AIMessage {
        AIMessage(role: .assistant, text: "", proposal: proposal)
    }

    private static func done(_ steps: [(AIProposedAction, String)], now: Date) -> AIMessage {
        var plan = AIPlan(steps: steps.map(\.0), followUps: [])
        plan.status = .applied
        plan.applied = steps.map { AIPlan.Applied(stepID: $0.0.id, result: $0.1, undo: ["created": "sample"]) }
        plan.undoUntil = now.addingTimeInterval(60)
        var message = AIMessage(role: .assistant, text: "")
        message.plan = plan
        return message
    }

    private static func sampleDo(now: Date) -> [AIMessage] {
        let add = AIProposedAction(kind: .createTask, module: .tasks, title: "Add task?", subtitle: "Uintas trip",
                                   body: "Bring the stove")
        let move = AIProposedAction(kind: .moveCalendarEvent, module: .calendar, title: "Move this event?",
                                    subtitle: "Monday, December 28, 10:00", body: "Dentist")
        return [AIMessage(role: .user, text: "Tell Dana I’ll bring the stove, add it to my list, and move the dentist to Monday"),
                card(AIProposedAction(kind: .sendMessage, module: .messages, title: "Send this message?",
                                      recipientOrTarget: "Dana Whitfield", body: "I’ll bring the stove", metadata: ["chat": "sample"])),
                done([(add, "Approved · added")], now: now), card(move)]
    }

    private static func sampleAll(now: Date) -> [AIMessage] {
        let rows: [(AIProposedAction, String)] = [
            (AIProposedAction(kind: .saveReaderNote, module: .reader, title: "Save note?", body: "No fires",
                              metadata: ["title": "Cabin rules"]), "Approved · saved"),
            (AIProposedAction(kind: .playNow, module: .player, title: "Play?", body: "Harbor Lights"), "Approved · playing"),
            (AIProposedAction(kind: .setAlarm, module: .clock, title: "Set alarm?", body: "Early start",
                              metadata: ["when": String(now.addingTimeInterval(31_740).timeIntervalSince1970)]), "Approved · alarm set"),
            (AIProposedAction(kind: .logFood, module: .health, title: "Log food?", body: "yogurt, 6 oz",
                              metadata: ["kcal": "165"]), "Approved · logged"),
            (AIProposedAction(kind: .saveBookmark, module: .web, title: "Bookmark?", body: "Trail conditions"),
             "Approved · bookmarked in Trip planning"),
        ]
        return [card(AIProposedAction(kind: .newEmail, module: .mail, title: "Send email?", recipientOrTarget: "ranger@example.com",
                                      body: "Thank you, we’ll check in at 7.", metadata: ["subject": "Check-in"])),
                card(AIProposedAction(kind: .draftPost, module: .social, title: "Draft post", body: "Four days in the Uintas. Bring me snow.",
                                      metadata: ["audience": "everyone"])),
                card(AIProposedAction(kind: .callPerson, module: .contacts, title: "Call?", recipientOrTarget: "Leo Marsh",
                                      subtitle: "Mobile", body: "801 555 0142")),
                done(rows, now: now)]
    }
}
#endif
