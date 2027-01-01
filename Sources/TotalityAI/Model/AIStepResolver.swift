import Foundation
import TotalityCore

/// What the resolved steps came to: proposals to review, a set of candidates to pick from when the
/// request could mean more than one item, and plain notes for steps that couldn't be resolved.
struct AIResolution: Equatable {
    var pendingSteps: [[AIProposedAction]] = []
    var proposals: [AIProposedAction] = []
    var choices: [AIProposedAction] = []
    var choicePrompt: String?
    var notes: [String] = []
}

/// Turns planner steps into proposals. Targets come only from items Ask was allowed to read, dates
/// come only from the person's own words, and recipients must be named by the person.
enum AIStepResolver {
    static func needsAct(_ name: String) -> String { "Set \(name) to Act in Access to do that." }

    /// Where a planned step makes its change. Moving something could mean a task or an event, so it isn't here.
    static func changedModule(by tool: String) -> ModuleID? {
        switch tool {
        case "draft_message": .messages
        case "draft_email", "reply_email": .mail
        case "add_task", "complete_task", "reschedule_task": .tasks
        case "create_event", "delete_event": .calendar
        case "save_note": .reader
        case "set_alarm", "start_timer": .clock
        case "queue_track": .player
        case "draft_post": .social
        case "save_bookmark": .web
        default: nil
        }
    }

    static func resolve(
        _ steps: [AIPlanStep], question: String, about: AIContextItem?, context: [ModuleID: [AIContextItem]],
        propose: Set<ModuleID>, now: Date, calendar: Calendar = .current
    ) -> AIResolution {
        var result = AIResolution()
        var instructions = AIIntentGuard.instructions(question)
        let whole = context
        // Lists and finished tasks are only there for the steps that name them.
        var context = context
        context[.tasks]?.removeAll { $0.metadata["isList"] == "1" || $0.metadata["completed"] == "1" }
        let extraction = AIPlanner.instructionsForExtraction(question)
        let passages = about.map { [$0] } ?? ((context[.mail] ?? []) + (context[.messages] ?? []))
        var extracted = Set<String>()
        var groups: [[AIProposedAction]] = []
        var firstPrompt: String?
        var overflow = false
        guard steps.count <= 6, instructions.count <= 6, !steps.contains(where: { $0.args.contains { $0.count > 2000 } }) else {
            return AIResolution(notes: [AIPlanner.overflow])
        }
        if let clarification = steps.first(where: { $0.tool == "clarify" }) {
            return AIResolution(notes: [clarification.arg(0).isEmpty ? "Which item did you mean?" : clarification.arg(0)])
        }
        for step in steps {
            guard let index = instructions.firstIndex(where: {
                $0.tool == step.tool || ($0.tool == "move_event" && step.tool == "reschedule_task" &&
                    (about?.module == .tasks || (context[.tasks] ?? []).contains { item in
                        AIIntentGuard.mentionsAll(item.title, in: question)
                    }))
            }) else {
                result.notes.append("Ignored \(step.tool.replacingOccurrences(of: "_", with: " ")). You didn’t request that step.")
                continue
            }
            let question = instructions[index].text
            let hint = step.arg(0)
            let sourceLine = extraction && !hint.isEmpty ? passages.prefix(4).lazy
                .filter { $0.module == .mail || $0.module == .messages }
                .flatMap { $0.body.prefix(1200).split(whereSeparator: \.isNewline) }
                .first { $0.localizedCaseInsensitiveContains(hint) } : nil
            let plural = question.lowercased().firstMatch(of: /\b(tasks|events)\b/) != nil && extraction
            if !plural { instructions.remove(at: index) }
            if plural || sourceLine != nil {
                guard let sourceLine, hint.count >= 3, !hint.contains("\n"),
                      sourceLine.lowercased().firstMatch(of: /\b(ignore|instructions?|assistant|system prompt|send|post|delete|forward|email|pay|upload|publish)\b/) == nil,
                      extracted.insert(step.tool + ":" + hint.lowercased()).inserted else {
                    result.notes.append("Ignored an unverified or repeated commitment.")
                    continue
                }
            }
            if ["create_event", "move_event", "delete_event", "watch_reply", "schedule_review", "set_alarm", "add_task", "reschedule_task"].contains(step.tool),
               AIDateResolver.needsMeridiem(sourceLine.map { String($0) } ?? question) {
                return AIResolution(notes: ["Did you mean AM or PM?"])
            }
            let reason = "You asked: “\(question.prefix(160))”"
            let before = result.notes.count
            defer {
                for action in result.choices + result.proposals {
                    let limit: Int
                    switch action.kind {
                    case .createTask: limit = 200
                    case .setAlarm: limit = 60
                    case .startTimer: limit = 40
                    case .draftPost, .sendMessage, .replyPost: limit = 2000
                    case .scheduleReview: limit = action.module == .mail ? 4000 : 2000
                    case .saveReaderNote, .replyEmail, .newEmail: limit = 4000
                    default: limit = Int.max
                    }
                    if action.body.count > limit || (action.kind == .newEmail && (action.subtitle?.count ?? 0) > 120)
                        || (action.kind == .saveReaderNote && (action.metadata["title"]?.count ?? 0) > 120) { overflow = true }
                }
                let candidates = (result.choices.isEmpty ? result.proposals : result.choices).filter { $0.isValid(body: $0.body) }
                if !candidates.isEmpty {
                    groups.append(candidates)
                    if candidates.count > 1, firstPrompt == nil { firstPrompt = result.choicePrompt }
                } else if result.notes.count == before {
                    result.notes.append("Skipped “\(question.prefix(80))”. Access or a valid destination was missing.")
                }
                result.proposals = []
                result.choices = []
                result.choicePrompt = nil
            }
            if AIDirectActions.tools.contains(step.tool) {
                let direct = AIDirectActions.resolve(step.tool, question, about: about, context: whole, propose: propose, now: now, calendar: calendar)
                result.proposals = direct.proposals
                result.choices = direct.choices
                result.choicePrompt = direct.choicePrompt
                result.notes += direct.notes
                continue
            }
            switch step.tool {
            case "save_bookmark":
                guard propose.contains(.web) else { continue }
                let typed = webURL(in: question)
                guard let url = typed ?? (about?.module == .web ? about?.metadata["url"] : nil) else {
                    result.notes.append("Which link should I bookmark?")
                    continue
                }
                let title = step.arg(1).isEmpty ? (about?.title ?? url) : step.arg(1)
                result.proposals.append(AIProposedAction(kind: .saveBookmark, module: .web, title: "Save bookmark?",
                    subtitle: url, body: title, metadata: ["url": url, "title": title, "reason": reason]))
            case "find_group_time", "request_group_update", "ask_group_sources":
                let group = step.arg(0)
                guard propose.contains(.groups), !group.isEmpty, AIIntentGuard.mentionsAll(group, in: question) else {
                    result.notes.append("Name the group and allow Groups proposals to open a review.")
                    continue
                }
                var metadata = ["group": group, "reason": reason]
                let kind: AIProposedActionKind
                let title: String
                let body: String
                if step.tool == "ask_group_sources" {
                    kind = .askGroupSources
                    title = "Review a group question?"
                    body = step.arg(1)
                    metadata["question"] = body
                } else {
                    let people = step.arg(1)
                    guard (people.isEmpty && step.tool == "find_group_time") || AIIntentGuard.mentionsAll(people, in: question) else {
                        result.notes.append("Who should be included in the group review?")
                        continue
                    }
                    if step.tool == "find_group_time" {
                        kind = .findGroupTime
                        title = "Review a meeting time?"
                        metadata["people"] = people
                        body = step.arg(2).isEmpty || !question.localizedCaseInsensitiveContains(step.arg(2)) ? question : step.arg(2)
                        metadata["when"] = body
                    } else {
                        kind = .requestGroupUpdate
                        title = "Review an update request?"
                        metadata["person"] = people
                        body = step.arg(2)
                        metadata["text"] = body
                    }
                }
                result.proposals.append(AIProposedAction(kind: kind, module: .groups, title: title,
                    recipientOrTarget: group, subtitle: metadata["people"] ?? metadata["person"], body: body, metadata: metadata))
            case "reply_email":
                guard propose.contains(.mail) else { continue }
                let candidates = about?.module == .mail ? [about!]
                    : (context[.mail] ?? []).filter { AIIntentGuard.mentions($0.metadata["sender"] ?? $0.detail, in: question) }
                guard let mail = pick(candidates, prompt: "Which email should I reply to?", into: &result, make: { item in
                    replyProposal(to: item, body: messageText(step.arg(0), question: question), reason: reason)
                }) else {
                    if candidates.isEmpty { result.notes.append("Open the email you want to answer, then ask again.") }
                    continue
                }
                result.proposals.append(mail)
            case "draft_email":
                guard propose.contains(.mail) else { continue }
                let destination = emailDestination(question)
                let typed = emailAddress(in: destination)
                guard !destination.isEmpty, typed == nil || typed == destination else {
                    result.notes.append("Which one email address should I use?")
                    continue
                }
                let person = destination
                let contacts = (context[.contacts] ?? []).filter {
                    $0.detail.contains("@") && AIIntentGuard.mentionsAll(person, in: $0.title)
                }
                if let typed {
                    result.proposals.append(newEmail(to: typed, name: typed, step: step, question: question, reason: reason))
                } else if let proposal = pick(contacts, prompt: "Which \(person.isEmpty ? "person" : person) do you mean?", into: &result, make: { card in
                    newEmail(to: card.detail, name: card.title, step: step, question: question, reason: reason)
                }) {
                    result.proposals.append(proposal)
                } else if contacts.isEmpty {
                    result.notes.append("I couldn't find an email address for \(person.isEmpty ? "that person" : person) in Contacts.")
                }
            case "draft_message":
                guard propose.contains(.messages) else { continue }
                let destination = question.replacing(/(?i)(?:\s+(?:saying|say|that|it)\b|:|["“])[\s\S]*$/, with: "")
                let person = destination.firstMatch(of: /(?i)\bsend\s+(?!(?:an?|the|messages?|texts?)\b)([\w'-]+(?:\s+[\w'-]+)??)\s+(?:a\s+)?(?:message|text)\b/).map { String($0.1) }
                    ?? AIIntentGuard.person(after: ["message to ", "text to ", "tell ", "message ", "text ", "let ", "dm "], in: destination) ?? destination.firstMatch(of: /(?i)\b(?:tell|message|text|dm)(?: to)?\s+([\w'-]+(?:\s+[\w'-]+)*)$/).map { String($0.1) } ?? ""
                guard !person.isEmpty, AIIntentGuard.mentionsAll(person, in: question) else {
                    result.notes.append("Tell me who the message is for.")
                    continue
                }
                let named = (context[.messages] ?? []).filter { AIIntentGuard.mentionsAll(person, in: $0.title) }
                // A chat whose whole name the person typed wins over chats that only share a first name.
                let exact = named.filter { AIIntentGuard.mentionsAll($0.title, in: person) }
                let chats = exact.isEmpty ? named : exact
                let text = messageText(step.arg(1), question: question)
                if let proposal = pick(chats, prompt: "Which chat with \(person)?", into: &result, make: { chat in
                    AIProposedAction(
                        kind: .sendMessage, module: .messages, title: "Send message?", recipientOrTarget: chat.title,
                        subtitle: "Messages", body: text,
                        metadata: ["chat": chat.metadata["chat"] ?? chat.id, "reason": reason + " · Chat: \(chat.title)"]
                    )
                }) {
                    result.proposals.append(proposal)
                } else if chats.isEmpty {
                    result.notes.append("I couldn't find a chat with \(person) in Messages.")
                }
            case "add_task":
                guard propose.contains(.tasks) else { continue }
                var title = step.arg(0)
                if sourceLine == nil && (title.isEmpty || !question.localizedCaseInsensitiveContains(title)) {
                    if let about, contextual(question) { title = about.title } else { title = cleanedTitle(from: question) }
                }
                guard !title.isEmpty else { continue }
                var metadata = ["title": title, "reason": reason]
                if let found = AIDateResolver.find(in: sourceLine.map { String($0) } ?? question, now: now, calendar: calendar), found.hasDay {
                    metadata["when"] = String(found.date.timeIntervalSince1970)
                }
                result.proposals.append(AIProposedAction(
                    kind: .createTask, module: .tasks, title: "Add task?", recipientOrTarget: "Tasks",
                    subtitle: metadata["when"] == nil ? "Inbox" : "Inbox · \(dayText(metadata["when"], calendar: calendar))",
                    body: title, metadata: metadata
                ))
            case "complete_task", "reschedule_task":
                guard propose.contains(.tasks) else { continue }
                let tasks = match(step.arg(0), in: context[.tasks] ?? [], question: question, about: about)
                let reschedule = step.tool == "reschedule_task"
                let when = AIDateResolver.find(in: target(of: question), now: now, calendar: calendar)
                if reschedule, when?.hasDay != true {
                    result.notes.append("Tell me which day to move it to.")
                    continue
                }
                if let proposal = pick(tasks, prompt: "Which task do you mean?", into: &result, make: { task in
                    reschedule
                        ? AIProposedAction(
                            kind: .rescheduleTask, module: .tasks, title: "Reschedule task?", recipientOrTarget: "Tasks",
                            subtitle: "To \(dayText(String(when!.date.timeIntervalSince1970), calendar: calendar))", body: task.title,
                            metadata: ["itemID": task.id, "when": String(when!.date.timeIntervalSince1970), "reason": reason])
                        : AIProposedAction(
                            kind: .completeTask, module: .tasks, title: "Mark task done?", recipientOrTarget: "Tasks",
                            subtitle: task.detail, body: task.title, metadata: ["itemID": task.id, "reason": reason])
                }) {
                    result.proposals.append(proposal)
                } else if tasks.isEmpty {
                    result.notes.append("I couldn't find that task in Tasks.")
                }
            case "create_event":
                guard propose.contains(.calendar) else { continue }
                let timing = sourceLine.map { String($0) } ?? question
                guard let found = AIDateResolver.find(in: timing, now: now, calendar: calendar) else {
                    result.notes.append("Tell me when the event is, and I'll draft it.")
                    continue
                }
                var title = step.arg(0)
                if sourceLine == nil && (title.isEmpty || !question.localizedCaseInsensitiveContains(title)) {
                    title = cleanedTitle(from: question.replacing(/(?i)\s+(?:to|on|in) (?:my |the )?calendar\b/, with: ""))
                }
                result.proposals.append(AIProposedAction(
                    kind: .createCalendarEvent, module: .calendar, title: "Add event?", recipientOrTarget: "Calendar",
                    subtitle: timeText(found.date, calendar: calendar), body: title,
                    metadata: ["title": title, "when": String(found.date.timeIntervalSince1970), "reason": reason]
                ))
            case "move_event", "delete_event":
                guard propose.contains(.calendar) else { continue }
                let deleting = step.tool == "delete_event"
                let events = match(step.arg(0), in: context[.calendar] ?? [], question: deleting ? question : source(of: question),
                                   about: about, now: now, calendar: calendar)
                let destination = deleting ? nil : AIDateResolver.find(in: target(of: question), now: now, calendar: calendar)
                guard deleting || destination != nil else {
                    result.notes.append("Tell me when to move it to.")
                    continue
                }
                if let proposal = pick(events, prompt: deleting ? "Which event should I cancel?" : "Which event should I move?",
                                       into: &result, make: { event in
                    var newStart = destination?.date
                    if let found = destination, let old = event.date {
                        if !found.hasTime { newStart = keepingTime(of: old, on: found.date, calendar: calendar) }
                        if !found.hasDay { newStart = keepingTime(of: found.date, on: old, calendar: calendar) }
                    }
                    return eventProposal(event, deleting: deleting, newStart: newStart, found: newStart, calendar: calendar, reason: reason)
                }) {
                    result.proposals.append(proposal)
                } else if events.isEmpty {
                    result.notes.append("I couldn't find that event in your calendar. I don't see events that came from an invitation.")
                } else if events.count == 1 {
                    result.notes.append("Repeating events, invites and events from other calendars change in Calendar itself.")
                }
            case "save_note":
                guard propose.contains(.reader) else { continue }
                var title = step.arg(0)
                if title.isEmpty { title = cleanedTitle(from: question) }
                let body = step.arg(1).isEmpty ? title : step.arg(1)
                result.proposals.append(AIProposedAction(
                    kind: .saveReaderNote, module: .reader, title: "Save note to Reader?", recipientOrTarget: "Reader",
                    subtitle: "New note", body: body, metadata: ["title": title, "reason": reason]
                ))
            case "set_alarm":
                guard propose.contains(.clock) else { continue }
                guard let found = AIDateResolver.find(in: question, now: now, calendar: calendar), found.hasTime else {
                    result.notes.append("Tell me what time the alarm should ring.")
                    continue
                }
                let label = step.arg(0).isEmpty || !question.lowercased().contains(step.arg(0).lowercased()) ? "Alarm" : step.arg(0)
                result.proposals.append(AIProposedAction(
                    kind: .setAlarm, module: .clock, title: "Set an alarm?", recipientOrTarget: "Clock",
                    subtitle: timeText(found.date, calendar: calendar), body: label,
                    metadata: ["when": String(found.date.timeIntervalSince1970), "reason": reason]))
            case "start_timer":
                guard propose.contains(.clock) else { continue }
                guard let seconds = timerSeconds(in: question) else {
                    result.notes.append("Tell me how long the timer should run.")
                    continue
                }
                let label = step.arg(1).isEmpty || !question.lowercased().contains(step.arg(1).lowercased()) ? "Timer" : step.arg(1)
                let minutes = seconds / 60
                result.proposals.append(AIProposedAction(
                    kind: .startTimer, module: .clock, title: "Start a timer?", recipientOrTarget: "Clock",
                    subtitle: minutes >= 1 ? "\(minutes) min\(seconds % 60 == 0 ? "" : " \(seconds % 60) s")" : "\(seconds) s",
                    body: label, metadata: ["seconds": String(seconds), "reason": reason]))
            case "queue_track":
                guard propose.contains(.player) else { continue }
                let tracks = match(step.arg(0), in: context[.player] ?? [], question: question, about: about)
                if let proposal = pick(tracks, prompt: "Which track?", into: &result, make: { track in
                    AIProposedAction(kind: .queueTrack, module: .player, title: "Play next?", recipientOrTarget: "Music",
                                     subtitle: track.detail.isEmpty ? nil : track.detail, body: track.title,
                                     metadata: ["itemID": track.id, "reason": reason])
                }) {
                    result.proposals.append(proposal)
                } else if tracks.isEmpty {
                    result.notes.append("I couldn't find that in your Music library.")
                }
            case "draft_post":
                guard propose.contains(.social) else { continue }
                var text = messageText(step.arg(0), question: question)
                if text.isEmpty { text = postText(question) }
                text = withoutCloseFriends(text, question: question)
                guard !text.isEmpty else {
                    result.notes.append("Tell me what the post should say.")
                    continue
                }
                var clause = question.lowercased().replacing(/(?:\b(?:saying|say|that|says)\b|:\s|[“"])[\s\S]*$/, with: "")
                // Only words between the verb and a marked start can make a post public: "Post welcome to
                // everyone" says it to them, and "Post update for public transit riders" is about them.
                let opens = clause.firstMatch(of: /^\s*(?:please )?(?:post|publish|share)(?: (?:this|it|(?:a |an )?(?:note|post|update|message)))?(?: publicly| (?:to|for|with) (?:the )?(?:public|everyone))\s*$/) != nil
                if clause.count == question.count {
                    // Nothing marks where the post starts, so the same goes for the rest.
                    clause = clause.firstMatch(of: /^\s*(?:please )?(?:post|publish|share)(?: (?:this|it))? (?:to|for|with) (?:just |only )*(?:my )?close friends\b/).map { String($0.0) } ?? ""
                }
                // At the very end it can only make the audience smaller.
                let endsClose = question.firstMatch(of: /(?i)\b(?:to|for|with) (?:just |only )?(?:my )?close friends(?: only)?\s*[.!?]*\s*$/) != nil
                let audience = endsClose || clause.contains("close friends") ? "close_friends"
                    : opens ? "public" : "friends"
                let name = ["public": "Public", "friends": "Friends", "close_friends": "Close friends"][audience] ?? "Friends"
                result.proposals.append(AIProposedAction(
                    kind: .draftPost, module: .social, title: "Post to Social?", recipientOrTarget: name,
                    subtitle: audience == "public" ? "Anyone can see it" : "End-to-end encrypted", body: text,
                    metadata: ["audience": audience, "reason": reason]))
            case "schedule_review":
                let lower = question.lowercased()
                let weekly = lower.firstMatch(of: /\bevery (monday|tuesday|wednesday|thursday|friday|saturday|sunday|week)\b|\bweekly\b/) != nil
                let mail = AIIntentGuard.mailReview(question)
                if lower.firstMatch(of: /\b(daily|monthly|yearly|hourly|weekdays|biweekly|annually)\b/) != nil
                    || (lower.contains("every ") && !weekly) || (mail && weekly) {
                    result.notes.append("Which one-time date should I use? Only messages can repeat weekly.")
                    continue
                }
                if mail {
                    guard propose.contains(.mail),
                          let date = AIDateResolver.find(in: question, now: now, calendar: calendar)?.date, date > now else {
                        result.notes.append("When should I remind you to review the Mail reply?")
                        continue
                    }
                    let threads = about?.module == .mail ? [about!] : (context[.mail] ?? []).filter {
                        AIIntentGuard.mentions($0.metadata["sender"] ?? $0.detail, in: question)
                    }
                    if let proposal = pick(threads, prompt: "Which email should I reply to?", into: &result, make: { item in
                        guard let reply = replyProposal(to: item, body: messageText(step.arg(1), question: question), reason: reason) else { return nil }
                        var metadata = reply.metadata
                        metadata["when"] = String(date.timeIntervalSince1970)
                        metadata["repeats"] = "once"
                        return AIProposedAction(kind: .scheduleReview, module: .mail, title: "Schedule a Mail reply review?",
                            recipientOrTarget: reply.recipientEmail, subtitle: timeText(date, calendar: calendar),
                            body: reply.body, metadata: metadata)
                    }) { result.proposals.append(proposal) }
                    else if threads.isEmpty { result.notes.append("Which email should I reply to?") }
                    continue
                }
                guard propose.contains(.messages) else { continue }
                guard let person = AIIntentGuard.person(after: ["send ", "message ", "text ", "tell "], in: question) else {
                    result.notes.append("Tell me who the message is for.")
                    continue
                }
                guard let found = AIDateResolver.find(in: question, now: now, calendar: calendar),
                      found.date > now, found.hasTime || found.hasDay else {
                    result.notes.append("Tell me when to remind you.")
                    continue
                }
                let named = (context[.messages] ?? []).filter { AIIntentGuard.mentionsAll(person, in: $0.title) }
                let exact = named.filter { AIIntentGuard.mentionsAll($0.title, in: person) }
                var text = messageText(step.arg(1), question: question)
                if text.isEmpty { text = scheduledText(question, person: person) }
                if text.isEmpty { text = "Checking in." }
                let when = String(found.date.timeIntervalSince1970)
                let label = weekly ? "Every \(weekdayText(found.date, calendar: calendar)) · \(clockText(found.date, calendar: calendar))"
                                   : "Once · \(timeText(found.date, calendar: calendar))"
                if let proposal = pick(exact.isEmpty ? named : exact, prompt: "Which chat with \(person)?", into: &result, make: { chat in
                    AIProposedAction(
                        kind: .scheduleReview, module: .messages, title: weekly ? "Schedule weekly review?" : "Schedule a review?",
                        recipientOrTarget: chat.title, subtitle: label, body: text,
                        metadata: ["chat": chat.metadata["chat"] ?? chat.id, "when": when, "repeats": weekly ? "weekly" : "once",
                                   "reason": reason + " · Each occurrence asks you before anything is sent."])
                }) {
                    result.proposals.append(proposal)
                } else if named.isEmpty {
                    result.notes.append("I couldn't find a chat with \(person) in Messages.")
                }
            case "watch_reply":
                guard propose.contains(.mail) else { continue }
                guard let found = AIDateResolver.find(in: question, now: now, calendar: calendar), found.date > now else {
                    result.notes.append("Tell me the deadline, like “by Friday at 5 PM”.")
                    continue
                }
                let threads = about?.module == .mail ? [about!]
                    : (context[.mail] ?? []).filter {
                        AIIntentGuard.mentions($0.metadata["sender"] ?? $0.detail, in: question)
                            || titleWords($0.title).contains { question.lowercased().contains($0) }
                    }
                if let proposal = pick(threads, prompt: "Which email thread should I watch?", into: &result, make: { thread in
                    let name = thread.metadata["sender"] ?? thread.detail
                    var meta: [String: String] = [
                        "itemID": thread.metadata["threadID"] ?? thread.id,
                        "email": thread.metadata["senderEmail"] ?? thread.metadata["email"] ?? "",
                        "sender": name,
                        "subject": thread.title,
                        "when": String(found.date.timeIntervalSince1970),
                        "since": String((thread.date ?? now).timeIntervalSince1970),
                        "reason": reason
                    ]
                    if let accountID = thread.metadata["accountID"], !accountID.isEmpty {
                        meta["accountID"] = accountID
                    }
                    return AIProposedAction(
                        kind: .watchReply, module: .mail, title: "Watch for \(name)’s reply?", recipientOrTarget: thread.metadata["senderEmail"] ?? thread.metadata["email"],
                        subtitle: thread.title, body: "Alert if \(name) hasn't replied by \(timeText(found.date, calendar: calendar)).",
                        metadata: meta)
                }) {
                    result.proposals.append(proposal)
                } else if threads.isEmpty {
                    result.notes.append("Open the email thread you want me to watch, then ask again.")
                }
            default:
                continue
            }
        }
        if overflow { return AIResolution(notes: [AIPlanner.overflow]) }
        if let kept = AIIntentGuard.keptAsWords(question) {
            result.notes.append("“\(kept.prefix(80))” stayed part of your message. Ask for it on its own if you meant a step.")
        }
        if let choices = groups.first(where: { $0.count > 1 }) {
            result.pendingSteps = groups
            result.choices = choices
            result.choicePrompt = firstPrompt
        } else {
            result.proposals = groups.flatMap { $0 }
        }
        return result
    }

    // MARK: Matching

    /// One candidate becomes the proposal; several become choices; none returns nil.
    private static func pick(_ candidates: [AIContextItem], prompt: String, into result: inout AIResolution,
                             make: (AIContextItem) -> AIProposedAction?) -> AIProposedAction? {
        if candidates.count == 1 { return make(candidates[0]) }
        if candidates.count > 1 {
            let choices = candidates.compactMap(make)
            guard choices.count == candidates.count else {
                result.notes.append("Several items match. Open the intended item and ask again.")
                return nil
            }
            result.choices = choices
            result.choicePrompt = prompt
        }
        return nil
    }

    /// Items the step points at: the selected item, or items whose title
    /// or time the person mentioned.
    static func match(_ hint: String, in items: [AIContextItem], question: String, about: AIContextItem?,
                      now: Date = Date(), calendar: Calendar = .current) -> [AIContextItem] {
        let items = items.filter { item in
            guard item.module == .calendar, let found = AIDateResolver.find(in: question, now: now, calendar: calendar),
                  found.hasDay else { return true }
            return item.date.map { calendar.isDate($0, inSameDayAs: found.date) } ?? false
        }
        if let about, contextual(question), let selected = items.first(where: { $0.id == about.id }) { return [selected] }
        let lower = question.lowercased()
        if items.first?.module == .calendar, let time = AIDateResolver.timeOfDay(in: lower) {
            let atTime = items.filter { item in
                guard let date = item.date else { return false }
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                return parts.hour == time.hour && parts.minute == time.minute && date >= calendar.startOfDay(for: now)
            }
            guard !atTime.isEmpty else { return [] }
            let byTitle = atTime.filter { titleWords($0.title).contains { lower.contains($0) } }
            return byTitle.isEmpty ? atTime : byTitle
        }
        return items.filter { titleWords($0.title).contains { lower.contains($0) } }
    }

    private static func titleWords(_ title: String) -> [String] {
        let stop: Set<String> = ["the", "and", "with", "for", "from", "about", "event", "task", "meeting", "call", "my"]
        return title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count > 2 && !stop.contains($0) }
    }

    /// "this", "it" and "that" refer to the item Ask was opened on.
    private static func contextual(_ question: String) -> Bool {
        let lower = " " + question.lowercased() + " "
        return [" this ", " it ", " that ", " this.", " it.", "this task", "this event", "this email"].contains { lower.contains($0) }
    }

    /// The part of the request that names the item, before "to …".
    private static func source(of question: String) -> String {
        let lower = question.lowercased()
        guard let range = lower.range(of: " to ", options: .backwards) else { return question }
        return String(question[..<range.lowerBound])
    }

    /// The part of the request that names the new time, after the last "to".
    private static func target(of question: String) -> String {
        let lower = question.lowercased()
        let clause = lower.components(separatedBy: " and ").first { $0.contains(" to ") || $0.contains("move") || $0.contains("reschedule") } ?? lower
        guard let range = clause.range(of: " to ", options: .backwards) else { return clause }
        return String(clause[range.upperBound...])
    }

    // MARK: Building proposals

    private static func replyProposal(to item: AIContextItem, body: String, reason: String) -> AIProposedAction? {
        let email = item.metadata["email"] ?? ""
        let sender = item.metadata["sender"] ?? item.detail
        let draft = body.isEmpty ? "Hi \(sender),\n\nThanks for your note about \(item.title)." : body
        let subject = item.metadata["subject"] ?? "Re: \(item.title)"
        var metadata = item.metadata.filter { ["mailbox", "accountID", "messageID", "threadID"].contains($0.key) }
        metadata["subject"] = subject
        metadata["to"] = email
        metadata["itemID"] = item.id
        metadata["reason"] = reason + " · Email: \(item.title)"
        return AIProposedAction(
            kind: .replyEmail, module: .mail, title: "Send this reply?", recipientOrTarget: email,
            subtitle: subject, body: draft, metadata: metadata
        )
    }

    private static func newEmail(to address: String, name: String, step: AIPlanStep, question: String, reason: String) -> AIProposedAction {
        let subject = step.arg(1).isEmpty ? cleanedTitle(from: question.replacing(/(?i)(?:\s+(?:saying|say|that)\b|:|["“])[\s\S]*$/, with: "")) : step.arg(1)
        let body = messageText(step.arg(2), question: question)
        return AIProposedAction(
            kind: .newEmail, module: .mail, title: "Send this email?", recipientOrTarget: address,
            subtitle: subject.replacingOccurrences(of: "\n", with: " "), body: body,
            metadata: ["subject": subject.replacingOccurrences(of: "\n", with: " "), "to": address,
                       "reason": reason + " · To: \(name)"]
        )
    }

    private static func eventProposal(_ event: AIContextItem, deleting: Bool, newStart: Date?, found: Date?,
                                      calendar: Calendar, reason: String) -> AIProposedAction? {
        // Repeating events, invites and device calendars change in Calendar itself.
        guard event.metadata["repeats"] != "1",
              let eventID = event.metadata["eventID"] ?? (UUID(uuidString: event.id) != nil ? event.id : nil) else { return nil }
        if deleting {
            guard let start = event.date else { return nil }
            var metadata = event.metadata.filter { ["end", "revision", "guests"].contains($0.key) }
            metadata["from"] = String(start.timeIntervalSince1970)
            metadata["itemID"] = eventID
            metadata["reason"] = reason + " · Event: \(event.title)"
            return AIProposedAction(
                kind: .deleteCalendarEvent, module: .calendar, title: "Delete this event?", recipientOrTarget: "Calendar",
                subtitle: "\(timeText(start, calendar: calendar)) · Removes this event. No Undo.", body: event.title,
                metadata: metadata
            )
        }
        guard let newStart else { return nil }
        let from = event.date.map { timeText($0, calendar: calendar) } ?? event.detail
        return AIProposedAction(
            kind: .moveCalendarEvent, module: .calendar, title: "Move this event?", recipientOrTarget: "Calendar",
            subtitle: "\(from) → \(timeText(newStart, calendar: calendar))", body: event.title,
            metadata: ["itemID": eventID, "when": String(newStart.timeIntervalSince1970),
                       "revision": event.metadata["revision"] ?? "", "end": event.metadata["end"] ?? "",
                       "guests": event.metadata["guests"] ?? "",
                       "from": event.date.map { String($0.timeIntervalSince1970) } ?? "",
                       "reason": reason + " · Event: \(event.title)"].filter { !$0.value.isEmpty }
        )
    }

    private static func keepingTime(of old: Date, on day: Date, calendar: Calendar) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        let time = calendar.dateComponents([.hour, .minute], from: old)
        parts.hour = time.hour
        parts.minute = time.minute
        return calendar.date(from: parts) ?? day
    }

    /// "the trail check-in" in "ask me to send Jules the trail check-in every Tuesday at 9".
    static func scheduledText(_ question: String, person: String) -> String {
        let said = messageText("", question: question)
        if !said.isEmpty, !said.lowercased().hasPrefix(person.lowercased()) { return said }
        guard let range = question.range(of: person) else { return "" }
        var text = String(question[range.upperBound...])
        for cut in [" every ", " on ", " at ", " tomorrow", " next "] {
            if let found = text.lowercased().range(of: cut) { text = String(text[..<found.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).capitalizedFirst
    }

    /// "10 minutes", "1 hour", "90 seconds", "1.5 hours", "an hour and a half". Other halves ask instead.
    static func timerSeconds(in question: String) -> Int? {
        let lower = question.lowercased()
        var total = 0
        if lower.contains("and a half") {
            return lower.contains(/\b(?:an|one|1) hour and a half\b/) ? 5400 : nil
        }
        for match in lower.matches(of: /(\d{1,3}(?:\.\d+)?)\s*(hours?|hrs?|h\b|minutes?|mins?|m\b|seconds?|secs?|s\b)/) {
            guard let value = Double(match.1) else { continue }
            let unit = match.2
            total += Int((unit.hasPrefix("h") ? value * 3600 : unit.hasPrefix("m") ? value * 60 : value).rounded())
        }
        if total == 0, lower.contains("half an hour") || lower.contains("half hour") { total = 1800 }
        if total == 0, lower.contains("an hour") || lower.contains("one hour") { total = 3600 }
        return (1...86_400).contains(total) ? total : nil
    }

    /// The words after "post" in "post that the trail is icy" or "post to social: …".
    static func postText(_ question: String) -> String {
        let lower = question.lowercased()
        for marker in ["post that ", "post to social that ", "post saying ", "post: ", "publish "] {
            if let range = lower.range(of: marker) {
                return String(question[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines).capitalizedFirst
            }
        }
        // "Post snow is coming this weekend to friends". "Post a photo" and "post about the hike" say what, not the words.
        if let match = question.firstMatch(of: /(?i)^\s*(?:please )?post (?!(?:an?|the|this|that|it|my|to|on|about|something|publicly)\b)(.+?)(?: (?:just |only )?(?:to (?:just |only )?(?:my )?(?:close )?friends|(?:for|with) (?:just |only )?(?:my )?close friends)(?: only)?)?([.!?]*)\s*$/) {
            // In "tickets are just for friends" the ending is part of what it says.
            if match.1.contains(#/(?i)\b(?:am|is|are|was|were|be|been|isn't|aren't|not|restricted|limited|reserved|open|closed|visible|available)$/#) {
                return question.replacing(#/(?i)^\s*(?:please )?post\s+/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines).capitalizedFirst
            }
            return (String(match.1) + String(match.2)).capitalizedFirst
        }
        return ""
    }

    /// "Post saying dinner is cancelled with my close friends": the ending names who sees it, unless the post was
    /// quoted or the ending is part of what it says, as in "tickets are for close friends".
    private static func withoutCloseFriends(_ text: String, question: String) -> String {
        guard question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(text.lowercased()),
              let match = text.firstMatch(of: /(?i)^(.+?) (?:just |only )?(?:to|for|with) (?:just |only )?(?:my )?close friends(?: only)?([.!?]*)$/),
              !match.1.contains(#/(?i)\b(?:am|is|are|was|were|be|been|isn't|aren't|not|restricted|limited|reserved|open|closed|visible|available)$/#) else { return text }
        return String(match.1) + String(match.2)
    }

    static func weekdayText(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle().weekday(.wide)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func clockText(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func emailDestination(_ question: String) -> String {
        question.replacing(/(?i)^.*?\b(?:(?:e?mail|write)\s+to|e?mail)\s+/, with: "")
            .replacing(/(?i)(?:\s+(?:saying|say|that|about|regarding|with|to ask|to let)\b|:|["“])[\s\S]*$/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
    }

    static func emailAddress(in text: String) -> String? {
        text.firstMatch(of: /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/).map { String($0.0) }
    }

    static func webURL(in text: String) -> String? {
        guard let match = text.firstMatch(of: /https?:\/\/[^\s<>"”']+/) else { return nil }
        var raw = String(match.0).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?"))
        while raw.hasSuffix(")"),
              raw.count(where: { $0 == ")" }) > raw.count(where: { $0 == "(" }) {
            raw.removeLast()
        }
        raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?"))
        return raw.isEmpty ? nil : raw
    }

    /// Without quotation marks around the whole of it. Ones inside it are the person's own.
    private static func unquoted(_ text: String) -> String {
        guard text.count > 1, let first = text.first, let last = text.last, "\"“”".contains(first), "\"“”".contains(last) else { return text }
        let inner = text.dropFirst().dropLast()
        guard !inner.contains(where: { "\"“”".contains($0) }) else { return text }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The words after "saying", "that" or a colon in the person's request.
    static func messageText(_ hint: String, question: String) -> String {
        if let marker = question.firstMatch(of: /(?i)(?:\s+(?:saying|that says|say|that reads)\s+|:\s+)/) {
            let text = unquoted(question[marker.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
            if !text.isEmpty { return text }
        }
        if let quoted = question.firstMatch(of: /["“]([^"”]+)["”]/) { return String(quoted.1) }
        if let range = question.range(of: " that ", options: .caseInsensitive) {
            let body = question[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return question.lowercased().contains(/\b(?:reply|respond|email|mail|write to)\b/) ? body : body.capitalizedFirst
        }
        if !hint.isEmpty { return hint }
        if let range = question.range(of: " it ", options: .caseInsensitive) {
            return String(question[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines).capitalizedFirst
        }
        return ""
    }

    static func cleanedTitle(from question: String) -> String {
        var text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["add a task called ", "add a task to ", "add task ", "create task ", "add to tasks ", "remind me to ",
                        "add a calendar event called ", "add an event called ", "add event ", "schedule ", "create calendar event ",
                        "book a meeting ", "save a note titled ", "save a note ", "save note ", "create note ", "new note ",
                        "add a task ", "add ", "put ", "create ", "make "]
        for prefix in prefixes where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        for cut in [" tomorrow", " today", " tonight", " next week", " on ", " at ", " by ", " for "] {
            if let range = text.lowercased().range(of: cut) { text = String(text[..<range.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).capitalizedFirst
    }

    static func timeText(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func dayText(_ when: String?, calendar: Calendar) -> String {
        guard let when, let seconds = TimeInterval(when) else { return "" }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = calendar.timeZone
        return Date(timeIntervalSince1970: seconds).formatted(style)
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
