import Foundation
import TotalityCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The two models that can do Ask's thinking, both on this iPhone. Ours stays the default until both have been
/// scored on a real phone.
enum AIEngineChoice: String, CaseIterable, Sendable {
    case ours, apple

    static let key = "ai.engine"
    static let scoresKey = "ai.engine.scores"

    static func chosen(_ defaults: UserDefaults = .standard) -> AIEngineChoice {
        defaults.string(forKey: key).flatMap(AIEngineChoice.init) ?? .ours
    }

    func choose(_ defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.key) }
}

/// Apple's own on-device model, where this iPhone has it. Nothing is downloaded and nothing leaves the phone.
enum AppleModel {
    static var isReady: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    static func generate(system: String, user: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *), isReady {
            return try await LanguageModelSession(instructions: system).respond(to: user).content
        }
        #endif
        throw AppleModelMissing()
    }

    /// Ours is held to the plan's shape while it writes. Apple's may put words or a code fence around it.
    static func plan(in text: String) -> String {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end else { return text }
        return String(text[start...end])
    }
}

struct AppleModelMissing: Error {}

/// One request from Ask's own tests, and the steps it calls for. None means it only asks something.
struct AIScoreQuestion: Sendable {
    let text: String
    let tools: [String]
    init(_ text: String, _ tools: [String]) {
        self.text = text
        self.tools = tools
    }
}

/// How many of the 100 each model planned right. Only these numbers are kept.
struct AIScores: Codable, Equatable, Sendable {
    var ours: Int?
    var apple: Int?

    static func saved(_ defaults: UserDefaults = .standard) -> AIScores {
        defaults.data(forKey: AIEngineChoice.scoresKey).flatMap { try? JSONDecoder().decode(AIScores.self, from: $0) } ?? AIScores()
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: AIEngineChoice.scoresKey)
    }
}

enum AIScoring {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)

    /// Made-up items, the same for both, so nothing of the person's own is read.
    static var context: [ModuleID: [AIContextItem]] {
        [.calendar: [AIContextItem(id: "E1", module: .calendar, title: "Standup", detail: "Today 3:00 PM")],
         .tasks: [AIContextItem(id: "T1", module: .tasks, title: "Pay rent", detail: "Friday")],
         .messages: [AIContextItem(id: "C1", module: .messages, title: "Jules", detail: "")],
         .mail: [AIContextItem(id: "M1", module: .mail, title: "Permit", detail: "Sam")]]
    }

    /// The number of questions planned with exactly the steps they call for, in order. `plan` gets the same
    /// instructions Ask itself sends.
    @MainActor
    static func score(_ questions: [AIScoreQuestion] = questions,
                      plan: @MainActor (String, String) async throws -> String,
                      progress: @MainActor (Int) -> Void = { _ in }) async throws -> Int {
        var right = 0
        for (index, question) in questions.enumerated() {
            try Task.checkCancellation()
            let output = try? await plan(AIPlanner.systemPrompt(now: now),
                                         AIPlanner.userPrompt(question: question.text, focused: nil, context: context))
            try Task.checkCancellation()
            // An answer that can't be read, or none at all, is wrong even when no step was wanted.
            if let output, let array = try? JSONSerialization.jsonObject(with: Data(AppleModel.plan(in: output).utf8)) as? [[String: Any]],
               array.compactMap({ $0["tool"] as? String }) == question.tools, array.count == question.tools.count {
                right += 1
            }
            progress(index + 1)
        }
        return right
    }

    static let questions: [AIScoreQuestion] = [
        .init("Add a task from this email", ["add_task"]),
        .init("Add a task to buy rope", ["add_task"]),
        .init("Add a task to call Sam", ["add_task"]),
        .init("Add a task to call mom", ["add_task"]),
        .init("Add a task to print the map", ["add_task"]),
        .init("Create a task to pack the stove", ["add_task"]),
        .init("Extract tasks from this email", ["add_task"]),
        .init("Add an event dinner for 6 tomorrow at 7 PM", ["create_event"]),
        .init("Create an event Friday at 5", ["create_event"]),
        .init("Create an event Friday at 5:30", ["create_event"]),
        .init("Put gear check on the calendar tomorrow at 3pm", ["create_event"]),
        .init("Schedule lunch with Ana tomorrow at 10am", ["create_event"]),
        .init("Move my 3pm to 4pm", ["move_event"]),
        .init("Move the dentist to Friday", ["move_event"]),
        .init("Move Friday’s 3 PM meeting to Monday", ["move_event"]),
        .init("Cancel standup", ["delete_event"]),
        .init("Delete design review", ["delete_event"]),
        .init("Delete the trail cleanup", ["delete_event"]),
        .init("Delete the gear swap", ["delete_event"]),
        .init("Move my dentist task to Friday", ["reschedule_task"]),
        .init("Reschedule pay rent", ["reschedule_task"]),
        .init("Reschedule my review to this afternoon", ["reschedule_task"]),
        .init("Mark this done", ["complete_task"]),
        .init("Draft a reply to Marco's email", ["reply_email"]),
        .init("Draft a reply to this email", ["reply_email"]),
        .init("Draft another reply to Marco", ["reply_email"]),
        .init("Reply to Sam's email", ["reply_email"]),
        .init("Reply to Dana", ["reply_email"]),
        .init("Reply to Priya", ["reply_email"]),
        .init("Reply saying I cannot attend", ["reply_email"]),
        .init("Reply thanks", ["reply_email"]),
        .init("Reply that I'll pay Friday", ["reply_email"]),
        .init("Email Alex Smith saying hello", ["draft_email"]),
        .init("Email Ana about lunch", ["draft_email"]),
        .init("Email ana@example.com about lunch", ["draft_email"]),
        .init("Email the team the notes", ["draft_email"]),
        .init("Message Jules saying hi", ["draft_message"]),
        .init("Message test_account2 that the stove is packed", ["draft_message"]),
        .init("Send Jules a message saying the gate is open", ["draft_message"]),
        .init("Send a message to Sam saying the gate is open", ["draft_message"]),
        .init("Tell Jules I'll call and update him", ["draft_message"]),
        .init("Tell Jules that lunch moved", ["draft_message"]),
        .init("Tell Jules hi", ["draft_message"]),
        .init("Tell Jules saying check the calendar", ["draft_message"]),
        .init("Tell Jules Moreau I'm running late", ["draft_message"]),
        .init("Text Jules the photos are ready to send", ["draft_message"]),
        .init("Text Sam: on my way", ["draft_message"]),
        .init("Send Jules a message about the photos to print", ["draft_message"]),
        .init("Every Tuesday at 9am, ask me to send Jules the trail check-in", ["schedule_review"]),
        .init("Remind me to text Jules every day at 8am", ["schedule_review"]),
        .init("Remind me to reply to this email tomorrow at 9am", ["schedule_review"]),
        .init("Tell me if Mara hasn't replied by Friday at 5pm", ["watch_reply"]),
        .init("Set an alarm for 6:30am tomorrow", ["set_alarm"]),
        .init("Set an alarm for 7am", ["set_alarm"]),
        .init("Start a 25 minute timer", ["start_timer"]),
        .init("Start a timer for 1 hour 15 minutes", ["start_timer"]),
        .init("Start a timer for half an hour", ["start_timer"]),
        .init("Play Holocene next", ["queue_track"]),
        .init("Play Alpine Morning next", ["queue_track"]),
        .init("Post Snow is coming this weekend to friends", ["draft_post"]),
        .init("Post about the hike to friends", ["draft_post"]),
        .init("Post publicly that the Mill Creek trail is icy", ["draft_post"]),
        .init("Post that it snowed", ["draft_post"]),
        .init("Post to friends saying the public library is closed", ["draft_post"]),
        .init("Bookmark https://route.test", ["save_bookmark"]),
        .init("Bookmark https://swift.org.", ["save_bookmark"]),
        .init("Request an update from Jordan", ["request_group_update"]),
        .init("Request an update from Jules in Trail group", ["request_group_update"]),
        .init("Find a time for Trail group with Jules Friday", ["find_group_time"]),
        .init("Find a time for Trail group with Jules and Sam Friday", ["find_group_time"]),
        .init("Ask Trail group sources which route", ["ask_group_sources"]),
        .init("Ask Band sources about lunch", ["ask_group_sources"]),
        .init("Move my 3pm to tomorrow and add a task to send the slides", ["move_event", "add_task"]),
        .init("Move my 3pm to tomorrow, add a task to send the slides, and tell Jules", ["move_event", "add_task", "draft_message"]),
        .init("What is due today?", []),
        .init("What is on my calendar?", []),
        .init("What tasks are open?", []),
        .init("What's on my calendar Saturday?", []),
        .init("What does my day look like?", []),
        .init("What's on my plate today?", []),
        .init("What did Sam's email say?", []),
        .init("What does my trip doc say?", []),
        .init("What else does she need?", []),
        .init("Summarize this", []),
        .init("Summarize my Mail", []),
        .init("Summarize my Mail and Tasks", []),
        .init("Summarize this invoice", []),
        .init("Summarize my Journal and Mail today", []),
        .init("Is the gate open yet?", []),
        .init("Can you send the permit today?", []),
        .init("When do the mobile proofs get exported?", []),
        .init("Who should I call this week?", []),
        .init("Which tasks did I delete?", []),
        .init("Are you free?", []),
        .init("When am I free with Jules?", []),
        .init("Find permit attachments", []),
        .init("Can we start the rollout on Thursday?", []),
        .init("Summarize my mail", []),
        .init("What did the group message say?", []),
        .init("What tasks are in this email?", [])
    ]
}
