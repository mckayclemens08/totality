#if DEBUG
import SwiftUI
import TotalityCore

/// Made-up threads for pictures. They're only drawn: nothing is read, saved or run.
extension AIHomeView {
    @MainActor static var sampleThread: [AIMessage]?

    @MainActor static var samplePage: String?
    // The first-use account has no threads. The picture also illustrates Earlier with saved examples.
    @MainActor private static var firstUseExamples: [AskThread]?
    @MainActor static var sampleEarlier: [AskThread]? { firstUseExamples ?? sampleThreads }
    @MainActor static var sampleThreads: [AskThread]?
    @MainActor static var sampleEntryProblem: AIWebSearchProblem? {
        samplePage == "ask" ? sampleThread?.last?.webSearch?.problem : nil
    }
    @MainActor static var sampleSuggestions: [AskSuggestion]?

    @MainActor public static func useDebugSample(page: String?, state: String = "sample", now: Date = Date()) {
        let state = page == "ask-off" ? "offline" : page == "ask-fail" ? "failed" : state
        let page = page == "ask-off" || page == "ask-fail" ? "ask" : page
        samplePage = page == "ask" && state == "empty" ? "ask-new" : page
        AIAccessView.useSampleGrants(page == "askaccess")
        let entry = page == "ask" || page == "ask-new" || page == "dictate" || page == "askaccess"
        sampleThreads = entry ? [
            AskThread(conversation: UUID(uuidString: "00000000-0000-0000-0000-000000000001"),
                      title: "Which layers for 18 degrees?", date: now.addingTimeInterval(-86_400)),
            AskThread(conversation: UUID(uuidString: "00000000-0000-0000-0000-000000000002"),
                      title: "Dentist before noon", date: now.addingTimeInterval(-3 * 86_400)),
        ] : nil
        sampleSuggestions = entry ? [
            AskSuggestion(title: "What’s my day?", question: "What’s my day?", module: .calendar),
            AskSuggestion(title: "Reply to Dana", question: "Reply to Dana", module: .messages),
            AskSuggestion(title: "Find the permit", question: "Find the permit", module: .reader),
        ] : nil
        sampleThread = switch page {
        case "ask-here": [
            AIMessage(role: .assistant, text: "", webSearch: AIWebSearch(
                query: "uinta wilderness fire order", question: "Is there a fire order?"))
        ]
        case "ask-on": sampleOn()
        case "ask-day": sampleDay(now: now)
        case "m-grant": [AIMessage(role: .user, text: "When do we leave for the trailhead?")]
        case "ask-do": sampleDo(now: now)
        case "ask-all": sampleAll(now: now)
        default: nil
        }
        firstUseExamples = samplePage == "ask-new" ? sampleThreads : nil
        if state == "empty" { sampleThreads = [] }
        // Ask answers on the phone, so what can be offline or fail to load is a web search.
        if let problem: AIWebSearchProblem = state == "offline" ? .offline : state == "failed" ? .down : nil {
            if page != "ask" { samplePage = "ask-on" }
            sampleThread = sampleSearch(problem)
        }
    }

    private static func sampleOn() -> [AIMessage] {
        var answer = AIMessage(role: .assistant, text: "At least 200 feet from lakes, streams and trails.")
        answer.claims = [AskClaim(text: answer.text, source: .init(module: .reader, title: "Backcountry permit", hit: nil, page: "Page 1"))]
        let choices = ["Where", "Which tent"].map {
            AIProposedAction(kind: .saveReaderNote, module: .reader, title: $0, body: $0)
        }
        return [AIMessage(role: .user, text: "How far from the lake do we have to camp?"), answer,
                AIMessage(role: .user, text: "And if it’s windy?"),
                AIMessage(role: .assistant, text: "Do you mean where to camp, or which tent?", choices: choices)]
    }

    private static func sampleDay(now: Date) -> [AIMessage] {
        var dentist = AIBrief.Row(time: "10:00", text: "Dentist", module: .calendar)
        dentist.detail = "Leave by 9:35"
        let brief = AIBrief(date: now, rows: [
            dentist,
            .init(time: "7:00", text: "Dinner with Priya", module: .calendar),
            .init(time: "Today", text: "Print permit", module: .tasks),
            .init(time: "Today", text: "Fuel canister", module: .tasks),
            .init(time: "Today", text: "Charge headlamp", module: .tasks),
            .init(time: "Weather", text: "41°, snow at 4 PM", module: .weather),
        ], note: nil)
        return [AIMessage(role: .user, text: "What’s my day?"), AIMessage(role: .assistant, text: "Your day:", brief: brief)]
    }

    private static func sampleSearch(_ problem: AIWebSearchProblem) -> [AIMessage] {
        var search = AIWebSearch(query: "uinta wilderness fire order", question: "Is there a fire order?")
        search.status = .failed
        search.problem = problem
        return [AIMessage(role: .user, text: "Is there a fire order?"),
                AIMessage(role: .assistant, text: "That one needs the web.", webSearch: search)]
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
