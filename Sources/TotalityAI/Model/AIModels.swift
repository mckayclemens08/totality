import TotalityUI
import Foundation
import TotalityCore

public enum AIScope: String, Codable, Sendable {
    case read, propose
}

public enum AIAccessMode: String, CaseIterable, Sendable {
    case off = "Off"
    case read = "Read"
    case act = "Act"

    /// What the screens call it. The stored word stays as it was.
    var title: String { self == .act ? "Read and suggest" : rawValue }

    var systemImage: String {
        switch self {
        case .off: "xmark"
        case .read: "eye"
        case .act: "checkmark"
        }
    }
}

public enum AISensitiveSource: Codable, Hashable, Sendable {
    case journal
    case appleHealth
    case outsideMailbox(UUID)

    public var module: ModuleID {
        switch self {
        case .journal: .reader
        case .appleHealth: .health
        case .outsideMailbox: .mail
        }
    }
}

public struct AIOutsideMailbox: Identifiable, Sendable {
    public let id: UUID
    public let label: String

    public init(id: UUID, label: String) {
        self.id = id
        self.label = label
    }
}

/// Per-module access rule. Every module starts with `read = false` and `propose = false`.
public struct AIAccessGrant: Codable, Sendable, Equatable, Identifiable {
    public let module: ModuleID
    public let name: String
    public let supportsPropose: Bool
    public var read: Bool
    public var propose: Bool
    public var lastUsed: Date?
    // Absent in older sealed grants. Every sensitive source starts off.
    private var sensitiveSources: Set<AISensitiveSource>?

    public var id: ModuleID { module }

    public init(
        module: ModuleID,
        name: String,
        supportsPropose: Bool = true,
        read: Bool = false,
        propose: Bool = false,
        lastUsed: Date? = nil
    ) {
        self.module = module
        self.name = name
        self.supportsPropose = supportsPropose
        self.read = read
        self.propose = supportsPropose && read && propose
        self.lastUsed = lastUsed
    }

    public var isAnyGranted: Bool { read || propose }

    public var mode: AIAccessMode {
        if supportsPropose && propose && read { return .act }
        return read ? .read : .off
    }

    public func allows(_ source: AISensitiveSource) -> Bool {
        read && source.module == module && sensitiveSources?.contains(source) == true
    }

    mutating func setSensitiveSource(_ source: AISensitiveSource, enabled: Bool) {
        guard source.module == module else { return }
        if enabled && read {
            sensitiveSources = (sensitiveSources ?? []).union([source])
        } else {
            sensitiveSources?.remove(source)
        }
    }

    mutating func setMode(_ mode: AIAccessMode) {
        read = mode != .off
        propose = mode == .act && supportsPropose
        if !read { sensitiveSources = nil }
    }

    mutating func restoreSensitiveSources(from saved: Self) {
        sensitiveSources = read ? saved.sensitiveSources?.filter { $0.module == module } : nil
    }

    public static let defaultOrder: [(module: ModuleID, name: String, supportsPropose: Bool)] = [
        (.mail, "Mail", true),
        (.messages, "Messages", true),
        (.calendar, "Calendar", true),
        (.tasks, "Tasks", true),
        (.reader, "Reader", true),
        (.social, "Social", true),
        (.photos, "Photos", true),
        (.health, "Health", true),
        (.player, "Music", true),
        (.weather, "Weather", false),
        (.clock, "Clock", true),
        (.contacts, "People", true),
        (.hiking, "Hiking", false),
        (.news, "News", false),
        (.web, "Web", true),
        (.groups, "Groups", true),
        (.calls, "Calls", false),
    ]

    public static var emptyGrants: [ModuleID: AIAccessGrant] {
        var map: [ModuleID: AIAccessGrant] = [:]
        for entry in defaultOrder {
            map[entry.module] = AIAccessGrant(module: entry.module, name: entry.name, supportsPropose: entry.supportsPropose)
        }
        return map
    }
}

/// Decrypted on-device item returned by a granted module bridge. Never leaves the iPhone.
public struct AIContextItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let module: ModuleID
    public let title: String
    public let detail: String
    public let body: String
    public let date: Date?
    public let metadata: [String: String]
    public let reference: SearchHit?
    /// The source permits live inference only, so answers using it stay in memory.
    public let isEphemeral: Bool?

    public init(
        id: String,
        module: ModuleID,
        title: String,
        detail: String = "",
        body: String = "",
        date: Date? = nil,
        metadata: [String: String] = [:],
        reference: SearchHit? = nil,
        isEphemeral: Bool? = nil
    ) {
        self.id = id
        self.module = module
        self.title = title
        self.detail = detail
        self.body = body
        self.date = date
        self.metadata = metadata
        self.reference = reference
        self.isEphemeral = isEphemeral
    }
}

/// Summary chip shown under a turn to make every tool read visible.
public struct AIToolUsage: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let module: ModuleID
    public let count: Int
    public let label: String
    /// What was read, so each can be opened from under the answer.
    public var items: [SearchHit]?

    public init(id: UUID = UUID(), module: ModuleID, count: Int, label: String, items: [SearchHit]? = nil) {
        self.items = items
        self.id = id
        self.module = module
        self.count = count
        self.label = label
    }
}

public enum AIProposedActionKind: String, Codable, Sendable, CaseIterable {
    case replyEmail
    case newEmail
    case sendMessage
    case createTask
    case completeTask
    case rescheduleTask
    case createCalendarEvent
    case moveCalendarEvent
    case deleteCalendarEvent
    case saveReaderNote
    /// Schedules a send to be reviewed at a set time, once or every week. Nothing sends by itself.
    case scheduleReview
    /// Watches one email thread and says so if the sender hasn't replied by a deadline.
    case watchReply
    case setAlarm
    case startTimer
    /// Puts a track next in the play queue.
    case queueTrack
    /// A Social post, public or to Friends or Close friends. Always its own approval.
    case draftPost
    case findGroupTime, requestGroupUpdate, askGroupSources, saveBookmark
    // Recognised from the person's own words alone (`AIDirectActions`); the model never plans these.
    case moveTasks, shareDoc, sendPhotos, replyPost, playNow, toggleAlarm, callPerson, logFood, setHealthGoal

    public var module: ModuleID {
        switch self {
        case .replyEmail, .newEmail: .mail
        case .sendMessage, .scheduleReview: .messages
        case .watchReply: .mail
        case .setAlarm, .startTimer, .toggleAlarm: .clock
        case .queueTrack, .playNow: .player
        case .draftPost, .replyPost: .social
        case .sendPhotos: .photos
        case .callPerson: .contacts
        case .logFood, .setHealthGoal: .health
        case .findGroupTime, .requestGroupUpdate, .askGroupSources: .groups
        case .saveBookmark: .web
        case .createTask, .completeTask, .rescheduleTask, .moveTasks: .tasks
        case .createCalendarEvent, .moveCalendarEvent, .deleteCalendarEvent: .calendar
        case .saveReaderNote, .shareDoc: .reader
        }
    }

    /// Sends and deletes reach other people or can't be taken back. Each one gets its own approval
    /// card with the exact recipient and full text, is never grouped and never has Undo.
    public var isOutward: Bool {
        switch self {
        case .replyEmail, .newEmail, .sendMessage, .deleteCalendarEvent, .draftPost, .shareDoc, .sendPhotos, .replyPost, .callPerson: true
        case .createTask, .completeTask, .rescheduleTask, .createCalendarEvent, .moveCalendarEvent, .saveReaderNote,
             .scheduleReview, .watchReply, .setAlarm, .startTimer, .queueTrack, .saveBookmark, .findGroupTime, .requestGroupUpdate, .askGroupSources,
             .moveTasks, .playNow, .toggleAlarm, .logFood, .setHealthGoal: false
        }
    }

    /// Kinds that only add something new, so they need no read of the module they add to.
    public static let creating: Set<AIProposedActionKind> = [.createTask, .createCalendarEvent, .saveReaderNote, .saveBookmark]
    static let creationModules: Set<ModuleID> = Set(creating.map(\.module))

    /// Where to look if the app closed while one of these was on its way. Nil for what stays on this
    /// iPhone, or only opens a screen where the person finishes it.
    var checkAfterSending: (words: String, module: ModuleID)? {
        switch self {
        case .replyEmail, .newEmail: ("Check Mail", .mail)
        case .sendMessage: ("Check Messages", .messages)
        case .sendPhotos: ("Check Photos", .photos)
        case .shareDoc: ("Check Reader", .reader)
        default: nil
        }
    }

    /// Inward changes the person can take back for five seconds after approving.
    public var isReversible: Bool { !isOutward && module != .groups }

    /// Outward-facing sends/posts/deletes always carry explicit warning labels.
    public var requiresExplicitSendWarning: Bool { isOutward }

    /// Actions that change an existing item need that item's ID.
    public var needsItemID: Bool {
        switch self {
        case .completeTask, .rescheduleTask, .moveCalendarEvent, .deleteCalendarEvent, .watchReply, .queueTrack,
             .shareDoc, .replyPost, .playNow, .toggleAlarm, .callPerson: true
        default: false
        }
    }

    /// Whether the words on the card can be changed before approving.
    public var isEditable: Bool {
        switch self {
        case .replyPost: true
        case .moveTasks, .sendPhotos, .setHealthGoal: false
        default: !needsItemID
        }
    }

    /// The approve button's words.
    public var approveLabel: String {
        switch self {
        case .replyEmail, .newEmail, .sendMessage, .sendPhotos: "Send"
        case .deleteCalendarEvent: "Delete"
        case .createTask, .createCalendarEvent: "Add"
        case .completeTask: "Mark done"
        case .rescheduleTask: "Reschedule"
        case .moveCalendarEvent, .moveTasks: "Move"
        case .saveReaderNote, .saveBookmark, .logFood, .setHealthGoal: "Save"
        case .scheduleReview: "Schedule"
        case .watchReply: "Watch"
        case .setAlarm: "Set alarm"
        case .startTimer: "Start"
        case .queueTrack: "Play next"
        case .draftPost, .replyPost: "Open draft"
        case .findGroupTime, .requestGroupUpdate, .askGroupSources: "Review"
        case .shareDoc: "Share"
        case .playNow: "Play"
        case .toggleAlarm: "Change"
        case .callPerson: "Call"
        }
    }
}

/// A draft action proposed by Ask Totality. Nothing runs without an explicit tap on Approve.
public struct AIProposedAction: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case pending, approved, declined
    }

    public let id: UUID
    public let kind: AIProposedActionKind
    public let module: ModuleID
    public internal(set) var title: String
    public let recipientOrTarget: String?
    public internal(set) var subtitle: String?
    public var body: String
    public var metadata: [String: String]
    public var status: Status

    /// Approved and on its way. Nothing on the card can be pressed.
    public var isSending: Bool { status == .pending && metadata["sending"] != nil }

    public var recipientEmail: String {
        (metadata["to"] ?? recipientOrTarget ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isValid(body: String) -> Bool {
        guard module == kind.module || (kind == .scheduleReview && module == .mail), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .replyEmail, .newEmail:
            let parts = recipientEmail.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
                && recipientEmail.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
                && recipientEmail.rangeOfCharacter(from: CharacterSet(charactersIn: ",;<>")) == nil
                && (recipientOrTarget == nil || recipientOrTarget == recipientEmail)
                && (metadata["subject"] ?? subtitle ?? "").rangeOfCharacter(from: .newlines) == nil
                && (subtitle == nil || metadata["subject"] == nil || subtitle == metadata["subject"])
        case .createCalendarEvent:
            guard let when = metadata["when"] else { return true }
            guard let time = TimeInterval(when) else { return false }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(time)
        case .saveReaderNote:
            return metadata["title"].map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
        case .createTask:
            return true
        case .sendMessage:
            return !(metadata["chat"] ?? "").isEmpty
        case .shareDoc:
            return !(metadata["itemID"] ?? "").isEmpty && !(metadata["handle"] ?? "").isEmpty && ["edit", "view"].contains(metadata["role"] ?? "")
        case .sendPhotos:
            return !itemIDs.isEmpty && itemIDs.count <= 10 && !(metadata["handle"] ?? "").isEmpty
        case .moveTasks:
            return !itemIDs.isEmpty && !(metadata["listID"] ?? "").isEmpty
        case .replyPost:
            return !(metadata["itemID"] ?? "").isEmpty && body.count <= 2000
        case .toggleAlarm:
            return !(metadata["itemID"] ?? "").isEmpty && ["0", "1"].contains(metadata["on"] ?? "")
        case .callPerson:
            return !(metadata["itemID"] ?? "").isEmpty && body.filter(\.isNumber).count >= 3
        case .logFood:
            return metadata["kcal"].flatMap(Double.init).map { (0...10_000).contains($0) } ?? false
        case .setHealthGoal:
            return ["protein", "carbs", "fat", "kcal", "steps"].contains(metadata["goal"] ?? "") && metadata["value"].flatMap(Double.init).map { $0 > 0 } ?? false
        case .playNow, .completeTask, .deleteCalendarEvent:
            return !(metadata["itemID"] ?? "").isEmpty
        case .setAlarm:
            guard let when = metadata["when"].flatMap(TimeInterval.init) else { return false }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(when)
        case .startTimer:
            return metadata["seconds"].flatMap(Int.init).map { (1...86_400).contains($0) } ?? false
        case .queueTrack:
            return !(metadata["itemID"] ?? "").isEmpty
        case .draftPost:
            return ["public", "friends", "close_friends"].contains(metadata["audience"] ?? "") && body.count <= 2000
        case .findGroupTime, .requestGroupUpdate, .askGroupSources:
            return metadata["group"] == recipientOrTarget && !(metadata["group"] ?? "").isEmpty
        case .saveBookmark:
            guard let raw = metadata["url"], raw == subtitle, let url = URL(string: raw),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.user == nil, url.password == nil else { return false }
            return !(url.host ?? "").isEmpty
        case .scheduleReview:
            if module == .mail {
                guard metadata["repeats"] == "once", !(metadata["itemID"] ?? "").isEmpty,
                      AIProposedAction(kind: .replyEmail, module: .mail, title: title, recipientOrTarget: recipientOrTarget,
                                       body: body, metadata: metadata).isValid(body: body) else { return false }
            } else if (metadata["chat"] ?? "").isEmpty || !["once", "weekly"].contains(metadata["repeats"] ?? "once") {
                return false
            }
            guard let when = metadata["when"].flatMap(TimeInterval.init) else { return false }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(when)
        case .watchReply:
            let email = metadata["email"] ?? ""
            guard !(metadata["itemID"] ?? "").isEmpty, email.contains("@"),
                  let when = metadata["when"].flatMap(TimeInterval.init) else { return false }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(when)
        case .rescheduleTask, .moveCalendarEvent:
            guard !(metadata["itemID"] ?? "").isEmpty, let when = metadata["when"].flatMap(TimeInterval.init) else { return false }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(when)
        }
    }

    /// What a receipt row says was done, with the line under it.
    public func receipt(result: String) -> (title: String, detail: String?) {
        let words = result.replacingOccurrences(of: "Approved · ", with: "")
        let time = metadata["when"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened) }
        switch kind {
        case .createTask, .createCalendarEvent: return ("Added: \(body)", subtitle)
        case .completeTask: return ("Done: \(body)", subtitle)
        case .rescheduleTask: return ("Rescheduled: \(body)", subtitle)
        case .moveTasks, .moveCalendarEvent: return ("Moved: \(body)", subtitle)
        case .saveReaderNote: return ("Saved note: \(metadata["title"] ?? "Note")", nil)
        case .saveBookmark:
            return (words.hasPrefix("bookmarked in ") ? "Bookmarked in \(words.dropFirst("bookmarked in ".count))" : "Bookmarked", body)
        case .playNow: return ("Playing \(body)", subtitle)
        case .queueTrack: return ("Playing next: \(body)", subtitle)
        case .setAlarm:
            return (time.map { "Alarm set for \($0)" } ?? "Alarm set",
                    words.contains("notification") ? "Set as a notification" : body)
        case .logFood: return ("Logged \(body)", metadata["kcal"].flatMap(Double.init).map { "\(Int($0.rounded())) calories" })
        case .toggleAlarm: return ("Alarm \(words): \(body)", subtitle)
        default:
            return (words.prefix(1).uppercased() + words.dropFirst() + ": \(body)", subtitle)
        }
    }

    /// The items a step covers, when there's more than one.
    public var itemIDs: [String] { (metadata["itemIDs"] ?? "").split(separator: ",").map(String.init) }

    /// What approving means for other people, said before anything leaves the iPhone.
    public var consequence: String? {
        switch kind {
        case .deleteCalendarEvent:
            metadata["guests"] == "1" ? "Guests won't be told. This can't be undone here." : "Deletes when you approve. This can't be undone here."
        case .moveCalendarEvent where metadata["guests"] == "1": "Guests won't be told."
        case .shareDoc: "Your private copy moves to Recently deleted in Reader. Lowering access later does not erase copies \(recipientOrTarget ?? "they") already received."
        case .sendPhotos: "Photos are encrypted on this iPhone before upload. A sent photo can't be unsent here."
        case .replyPost: metadata["public"] == "1" ? "Public replies are not encrypted, and anyone can read them. You post it in Social." : "You post it in Social."
        case .draftPost: "You post it in Social."
        case .callPerson: "Standard phone calls are not end-to-end encrypted."
        default: kind.isOutward ? "Sends when you approve. It can't be unsent." : nil
        }
    }

    /// What the card is for and who it reaches, said first.
    public var heading: String {
        let who = recipientOrTarget ?? ""
        switch kind {
        case .replyEmail, .newEmail: return "Mail to \(who.isEmpty ? recipientEmail : who)"
        case .sendMessage where !who.isEmpty: return "Message to \(who)"
        case .sendPhotos where !who.isEmpty: return "Send \(body) to \(who)"
        case .callPerson where !who.isEmpty: return "Call \(who)"
        case .replyPost where !who.isEmpty: return "Reply to \(who)"
        case .shareDoc where !who.isEmpty: return "Share with \(who)"
        default: return title.hasSuffix("?") ? String(title.dropLast()) : title
        }
    }

    /// Why the last yes didn't go through. The card stays, to try again or turn down.
    public var failure: String? { status == .pending ? metadata["failed"] : nil }

    /// Who it didn't reach, or what to check, after a send that went only in part.
    public var note: String? { status == .approved ? metadata["note"] : nil }

    public var opens: ModuleID? { status == .approved ? metadata["opens"].flatMap { ModuleID(rawValue: $0) } : nil }

    /// What the sending module said became of it, such as "Sent" or "Waiting in the Outbox".
    public var outcome: String? {
        guard status == .approved, let result = metadata["result"] else { return nil }
        let words = result.replacingOccurrences(of: "Approved · ", with: "")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Why Ask proposed this: the person's own request and the items it resolved against.
    public var reason: String? { metadata["reason"] }

    public init(
        id: UUID = UUID(),
        kind: AIProposedActionKind,
        module: ModuleID,
        title: String,
        recipientOrTarget: String? = nil,
        subtitle: String? = nil,
        body: String,
        metadata: [String: String] = [:],
        status: Status = .pending
    ) {
        self.id = id
        self.kind = kind
        self.module = module
        self.title = title
        self.recipientOrTarget = recipientOrTarget
        self.subtitle = subtitle
        self.body = body
        self.metadata = metadata
        self.status = status
    }
}

/// Several reversible steps approved together, with a short Undo window. Sends and deletes in the same
/// request are never part of it: they're offered one at a time once the window ends.
public struct AIPlan: Codable, Sendable, Equatable {
    public struct Applied: Codable, Sendable, Equatable {
        public let stepID: UUID
        public let result: String
        public let undo: [String: String]?
        /// Applied before a Try again that came after its Undo time ran out, so Undo leaves it.
        var settled: Bool? = nil
        /// Put back on its own, from its receipt row.
        var undone: Bool? = nil
    }

    public enum Status: String, Codable, Sendable {
        case pending, applied, undone, declined, failed
    }

    public var steps: [AIProposedAction]
    public var followUps: [AIProposedAction]
    public var status: Status
    public var applied: [Applied]
    public var undoUntil: Date?
    public var receipt: String?
    /// Steps that didn't happen, with why. Try again runs only these.
    public var failed: [Applied]?

    /// Whether Undo has anything to put back.
    public var canUndo: Bool { applied.contains { canUndo($0) } }

    func canUndo(_ item: Applied) -> Bool { item.settled != true && item.undone != true && item.undo != nil }

    public init(steps: [AIProposedAction], followUps: [AIProposedAction]) {
        self.steps = steps
        self.followUps = followUps
        self.status = .pending
        self.applied = []
        self.undoUntil = nil
        self.receipt = nil
    }

    /// Seconds Undo stays available after approval.
    public static var undoWindow: TimeInterval { NoticeDuration.undo }

    public var isValid: Bool {
        !steps.isEmpty && steps.allSatisfy { $0.kind.isReversible && $0.isValid(body: $0.body) }
            && followUps.allSatisfy { !$0.kind.isReversible && $0.isValid(body: $0.body) }
    }
}

/// The day at a glance, built from what Ask was allowed to read. Each row names its module.
public struct AIBrief: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public let time: String
        public let text: String
        public let module: ModuleID
        /// The event or task itself, to open it.
        public var source: SearchHit?
        /// "Leave by", when the travel time was already known.
        public var detail: String?
    }

    public let date: Date
    public let rows: [Row]
    public let note: String?
}

/// A web search Ask wants to run. The exact query is shown, and can be edited, before it leaves the iPhone.
public struct AIWebSearch: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case pending, searched, cancelled, failed }
    public var query: String
    public var status: Status
    /// The question it answers, kept so the results can be summarized for it.
    public var question: String
    /// Why a search that failed didn't run, and whether asking again could help.
    public var problem: AIWebSearchProblem?

    public init(query: String, question: String) {
        self.query = query
        self.question = question
        self.status = .pending
    }

    static func request(in question: String) -> AIWebSearch? {
        let lower = question.lowercased()
        let markers = ["search the web for ", "search online for ", "search the internet for ", "look up ", "google ",
                       "search the web ", "web search for ", "find online "]
        guard let marker = markers.first(where: { lower.hasPrefix($0) || lower.contains(" " + $0) }),
              let range = lower.range(of: marker) else { return nil }
        let query = question[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".?!")))
        guard !query.isEmpty else { return nil }
        return AIWebSearch(query: String(AISecretRedactor.redact(query).prefix(300)), question: AISecretRedactor.redact(question))
    }
}

/// One turn in the Ask Totality sheet.
public struct AIMessage: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
    }

    public let id: UUID
    public let role: Role
    public var text: String
    public let date: Date
    public let aboutLabel: String?
    public let conversationID: UUID?
    public let sourcesRead: [AIToolUsage]
    public var proposal: AIProposedAction?
    /// When a request could mean more than one item, Ask offers these and proposes nothing until one is picked.
    var pendingSteps: [[AIProposedAction]]?
    public var choices: [AIProposedAction]?
    public var choicePrompt: String?
    public var plan: AIPlan?
    public var brief: AIBrief?
    public var webSearch: AIWebSearch?
    /// The answer in parts, each with the thing it came from, or none.
    public var claims: [AskClaim]?

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        date: Date = Date(),
        aboutLabel: String? = nil,
        conversationID: UUID? = nil,
        sourcesRead: [AIToolUsage] = [],
        proposal: AIProposedAction? = nil,
        choices: [AIProposedAction]? = nil,
        choicePrompt: String? = nil,
        plan: AIPlan? = nil,
        brief: AIBrief? = nil,
        webSearch: AIWebSearch? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.date = date
        self.aboutLabel = aboutLabel
        self.conversationID = conversationID
        self.sourcesRead = sourcesRead
        self.proposal = proposal
        self.choices = choices
        self.choicePrompt = choicePrompt
        self.plan = plan
        self.brief = brief
        self.webSearch = webSearch
    }
}

/// Sealed audit record written every time Ask Totality reads a module, proposes an action, or changes a grant.
public struct AIActivityEntry: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case read = "Read"
        case proposed = "Proposed"
        case grant = "Grant"
    }

    public enum Outcome: String, Codable, Sendable {
        case ok, declined, info
    }

    public let id: UUID
    public let date: Date
    public let moduleName: String
    public let module: ModuleID?
    public let kind: Kind
    public let what: String
    public var result: String?
    public var outcome: Outcome
    public let source: SearchHit?
    /// Something left this phone. Optional, so older entries and older builds read on.
    public var sent: Bool?

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        moduleName: String,
        module: ModuleID? = nil,
        kind: Kind,
        what: String,
        result: String? = nil,
        outcome: Outcome = .info,
        source: SearchHit? = nil,
        sent: Bool? = nil
    ) {
        self.sent = sent
        self.id = id
        self.date = date
        self.moduleName = moduleName
        self.module = module
        self.kind = kind
        self.what = AISecretRedactor.redact(what)
        self.result = result.map(AISecretRedactor.redact)
        self.outcome = outcome
        // Only what's needed to reopen the item is kept, and its title is screened like the rest.
        self.source = source.map {
            SearchHit(module: $0.module, itemID: $0.itemID, title: AISecretRedactor.redact($0.title), date: $0.date)
        }
    }
}

/// Pinned Qwen 2.5 Instruct Q4_K_M weights supported by Ask Totality.
public enum LocalOpenModel: CaseIterable, Sendable {
    case qwen1_5B, qwen3B

    /// Every iPhone gets the 1.5B, the one the plan adapter was trained on: with it 88% of
    /// plans come out exactly right, and the 3B can’t use it. The 3B is only what 8 GB iPhones downloaded before
    /// 2026-12-23.
    public static let preferred = Self.qwen1_5B

    private var parameterCount: String { self == .qwen3B ? "3B" : "1.5B" }
    public var name: String { "Qwen 2.5 \(parameterCount) Instruct · Q4_K_M" }
    public var sizeLabel: String { ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .decimal) }
    public var filename: String { "qwen2.5-\(parameterCount.lowercased())-instruct-q4_k_m.gguf" }

    public var downloadURL: URL {
        let revision = self == .qwen3B ? "cc1e68eea5f05f88f41a6de1fc73110178f23715" : "91cad51170dc346986eccefdc2dd33a9da36ead9"
        return URL(string: "https://huggingface.co/Qwen/Qwen2.5-\(parameterCount)-Instruct-GGUF/resolve/\(revision)/\(filename)")!
    }

    public var byteCount: Int64 { self == .qwen3B ? 2_104_932_768 : 1_117_320_736 }

    public var sha256: String {
        switch self {
        case .qwen1_5B: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e"
        case .qwen3B: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d"
        }
    }
}

/// Local model status. Works offline and without Apple Intelligence.
public enum LocalModelStatus: Equatable, Sendable {
    case ready(modelName: String, sizeLabel: String)
    case notDownloaded(modelName: String, sizeLabel: String)
    case downloading(progress: Double)
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}


extension AIProposedAction {
    /// What the card shows, screened for secrets. IDs, addresses and other routing metadata stay as they
    /// are, so approving still reaches the right place.
    func redactingSecrets() -> AIProposedAction {
        var copy = self
        copy.title = AISecretRedactor.redact(title)
        copy.subtitle = subtitle.map(AISecretRedactor.redact)
        copy.body = AISecretRedactor.redact(body)
        if let reason = metadata["reason"] { copy.metadata["reason"] = AISecretRedactor.redact(reason) }
        return copy
    }
}

extension AIMessage {
    /// The whole message screened for secrets: its text, cards, choices, plan and brief (review 2026-12-13).
    func redactingSecrets() -> AIMessage {
        var copy = self
        copy.text = AISecretRedactor.redact(text)
        if var search = webSearch {
            search.query = AISecretRedactor.redact(search.query)
            search.question = AISecretRedactor.redact(search.question)
            copy.webSearch = search
        }
        copy.proposal = proposal?.redactingSecrets()
        copy.pendingSteps = pendingSteps?.map { $0.map { $0.redactingSecrets() } }
        copy.choices = choices?.map { $0.redactingSecrets() }
        if var plan {
            plan.steps = plan.steps.map { $0.redactingSecrets() }
            plan.followUps = plan.followUps.map { $0.redactingSecrets() }
            copy.plan = plan
        }
        copy.claims = claims?.map { AskClaim(text: AISecretRedactor.redact($0.text), source: $0.source) }
        if let brief {
            copy.brief = AIBrief(
                date: brief.date,
                rows: brief.rows.map { AIBrief.Row(time: $0.time, text: AISecretRedactor.redact($0.text), module: $0.module, source: $0.source,
                                              detail: $0.detail) },
                note: brief.note.map(AISecretRedactor.redact)
            )
        }
        return copy
    }
}
