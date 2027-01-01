import Foundation
import TotalityCore

/// Bridge supplied by the app so `TotalityAI` reads only module data explicitly allowed by the person
/// and executes approved proposals without importing any sibling module.
@MainActor
public protocol AISourceBridge: AnyObject {
    var defaultMailbox: String? { get }
    var outsideMailboxes: [AIOutsideMailbox] { get }
    /// Groups this phone always shares free/busy with, set from a group's Agents tab.
    var groupSharing: [AIGroupSharing] { get }
    func revokeGroupSharing(_ id: String)
    /// All events intersecting the window, including linked calendars. Throw if coverage is incomplete.
    func calendarEvents(in window: DateInterval, access: AIReadAccess) async throws -> [AIContextItem]
    /// Open a prefilled Groups review only, or save an approved Web bookmark and return Undo data.
    func performGroupOrBookmark(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution
    func canOpen(_ hit: SearchHit, access: AIReadAccess) -> Bool
    func fetchItems(for module: ModuleID, limit: Int, access: AIReadAccess) async throws -> [AIContextItem]
    func fetchItem(_ selection: AIAskContext, access: AIReadAccess) async throws -> AIContextItem?
    func execute(_ action: AIProposedAction, editedBody: String?) async throws -> String
    /// Runs an approved action and returns what Undo needs to put things back, if it can.
    func perform(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution
    /// Reverses an action `perform` applied, using the details it returned.
    func undo(_ action: AIProposedAction, info: [String: String]) async throws
    /// "Overlaps with …" for the time an event card shows, or nil.
    func overlapping(_ action: AIProposedAction, access: AIReadAccess) -> String?
    /// Runs one web search the person approved, with exactly this query, through Totality's search server.
    func webSearch(_ query: String) async throws -> [AIContextItem]
    /// Whether `email` has written in this thread since `since`. Nil when Mail can't tell right now.
    func replied(inThread threadID: String, from email: String, since: Date, access: AIReadAccess) async -> Bool?
}

/// The result of an approved action, with what Undo needs for reversible ones.
public struct AIExecution: Sendable, Equatable {
    public let result: String
    public let undo: [String: String]?
    /// What didn't go, said under the card.
    public let note: String?
    /// The part of the app where the rest of it can be seen to.
    public let opens: ModuleID?

    public init(result: String, undo: [String: String]? = nil, note: String? = nil, opens: ModuleID? = nil) {
        self.result = result
        self.undo = undo
        self.note = note
        self.opens = opens
    }
}

/// A group that gets this phone's free/busy without asking each time.
public struct AIGroupSharing: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let since: Date

    public init(id: String, name: String, since: Date) {
        self.id = id
        self.name = name
        self.since = since
    }
}

public extension AISourceBridge {
    func canOpen(_ hit: SearchHit, access: AIReadAccess) -> Bool { false }

    func calendarEvents(in window: DateInterval, access: AIReadAccess) async throws -> [AIContextItem] {
        throw AISourceBridgeError.notSupported
    }

    func performGroupOrBookmark(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution {
        try await perform(action, editedBody: editedBody)
    }

    var defaultMailbox: String? { nil }
    func overlapping(_ action: AIProposedAction, access: AIReadAccess) -> String? { nil }
    var outsideMailboxes: [AIOutsideMailbox] { [] }
    var groupSharing: [AIGroupSharing] { [] }
    func revokeGroupSharing(_ id: String) {}

    func perform(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution {
        AIExecution(result: try await execute(action, editedBody: editedBody))
    }

    func undo(_ action: AIProposedAction, info: [String: String]) async throws {
        throw AISourceBridgeError.notSupported
    }

    func webSearch(_ query: String) async throws -> [AIContextItem] {
        throw AISourceBridgeError.notSupported
    }

    func replied(inThread threadID: String, from email: String, since: Date, access: AIReadAccess) async -> Bool? { nil }

    func fetchItem(_ selection: AIAskContext, access: AIReadAccess) async throws -> AIContextItem? {
        throw AISourceBridgeError.notSupported
    }
}

/// The scope of a single bridge call. Exact-item approval never opens a module or a sensitive source.
public struct AIReadAccess: Sendable {
    public let question: String
    private let grant: AIAccessGrant
    private let oneTimeSelection: AIAskContext?
    private let mailGrant: AIAccessGrant?

    init(grant: AIAccessGrant, oneTimeSelection: AIAskContext? = nil, mailGrant: AIAccessGrant? = nil, question: String = "") {
        self.question = question
        self.grant = grant
        self.oneTimeSelection = oneTimeSelection
        self.mailGrant = mailGrant
    }

    /// Local dates stay in the calendar of the source, including a saved forecast place.
    public func requestedDay(now: Date, calendar: Calendar) -> Date? {
        if question.localizedCaseInsensitiveContains("yesterday") {
            return calendar.date(byAdding: .day, value: -1, to: now)
        }
        let source = question.replacing(/(?i)^(.*\b(?:move|reschedule|postpone|push)\b.*)\s+to\s+.*$/) { String($0.1) }
        guard let found = AIDateResolver.find(in: source, now: now, calendar: calendar), found.hasDay else { return nil }
        return found.date
    }

    /// The day the person named, for things that already happened: "Nov 14" or "Saturday" is the last one, not the next.
    public func requestedPastDay(now: Date, calendar: Calendar) -> Date? {
        guard let day = requestedDay(now: now, calendar: calendar) else { return nil }
        let today = calendar.startOfDay(for: now)
        guard calendar.startOfDay(for: day) > today, question.firstMatch(of: /\b20\d{2}\b/) == nil else { return day }
        let namesDate = question.lowercased().contains(/\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d|\b\d{1,2}\/\d{1,2}\b/)
        return calendar.date(byAdding: namesDate ? .year : .day, value: namesDate ? -1 : -7, to: day)
    }

    /// Steps Ask recognised in the person's own words, which need whole lists rather than the closest few items.
    public var directTools: Set<String> { AIIntentGuard.directTools(question) }

    /// Prefer matching local items before clipping to the model's budget. Preserve source order on ties.
    public func ranked<Item>(_ items: [Item], limit: Int, text: (Item) -> String) -> [Item] {
        let terms = Set(question.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { $0.count > 2 && !["the", "from", "what", "with", "and", "for"].contains($0) })
        guard !terms.isEmpty else { return Array(items.prefix(max(0, limit))) }
        return items.map { item in
            let value = text(item).lowercased()
            return (item, terms.filter { value.contains($0) }.count)
        }.sorted { $0.1 > $1.1 }.prefix(max(0, limit)).map { $0.0 }
    }

    public func allowsListing(_ module: ModuleID) -> Bool {
        oneTimeSelection == nil && grant.module == module && grant.read
    }

    public func allowsItem(_ selection: AIAskContext) -> Bool {
        guard selection.isItem, grant.module == selection.module else { return false }
        if let oneTimeSelection {
            return oneTimeSelection == selection && selection.allowsOneTimeRead
        }
        return grant.read
    }

    public func allows(_ source: AISensitiveSource) -> Bool {
        grant.allows(source)
    }

    public var canReadMailLinkedTasks: Bool {
        grant.module == .tasks && mailGrant?.module == .mail && mailGrant?.read == true
    }

    /// Tasks may contain copied mail data even after their source link has been removed.
    public func allowsTaskMailOrigins(_ origins: Set<TaskMailOrigin>, linkedMailboxes: Set<UUID>) -> Bool {
        guard !origins.isEmpty else { return true }
        guard canReadMailLinkedTasks else { return false }
        return origins.allSatisfy {
            switch $0 {
            case .totality: true
            case .outsideMailbox(let id): linkedMailboxes.contains(id) && mailGrant?.allows(.outsideMailbox(id)) == true
            case .unknown: false
            }
        }
    }
}

/// Why the web didn't answer, in the words Web itself uses.
public enum AIWebSearchProblem: String, Error, LocalizedError, Codable, Sendable, Equatable {
    case down, offline, signedOut, limitReached

    public var errorDescription: String? {
        switch self {
        case .down: "Search is down"
        case .offline: "You’re offline. Check your connection and try again."
        case .signedOut: "Sign in to search. Search runs on your server, so it needs your Totality sign-in."
        case .limitReached: "That’s a lot of searches. Try again in a little while."
        }
    }

    public var canRetry: Bool { self == .down || self == .offline || self == .limitReached }
}

public enum AISourceBridgeError: Error, LocalizedError, Equatable {
    case unavailable(String)
    case failed(String)
    case unreadable
    case notSupported

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .failed(let message): message
        case .unreadable: "There’s no readable text available for this item."
        case .notSupported: "Ask Totality can’t summarize this kind of item."
        }
    }
}
