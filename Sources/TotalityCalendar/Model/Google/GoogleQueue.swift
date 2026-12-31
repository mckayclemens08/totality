import Foundation
import TotalityCore

/// A change the person confirmed while Google couldn't be reached. Kept sealed on this device.
public struct QueuedGoogleChange: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case create, update, delete }

    public let id: UUID
    let kind: Kind
    public let account: String
    let calendar: String
    public let calendarTitle: String
    /// The event as it was opened, with its version. Nil for a new one.
    let event: GoogleCalendarEvent?
    let body: GoogleEventBody?
    let scope: EditScope
    /// How many later changed occurrences the person agreed to set back. Nil in older records.
    var reverting: Int?
    /// How many it stopped to ask about. Trying again after reading that agrees to it.
    var asked: Int?
    /// Why it stopped for good. Nil while it's only waiting.
    public internal(set) var problem: String?

    public var title: String { body?.title ?? event?.title ?? "" }
    public var isDelete: Bool { kind == .delete }

    init(id: UUID = UUID(), kind: Kind, account: String, calendar: String, calendarTitle: String,
         event: GoogleCalendarEvent?, body: GoogleEventBody?, scope: EditScope, reverting: Int? = nil) {
        self.id = id
        self.kind = kind
        self.account = account
        self.calendar = calendar
        self.calendarTitle = calendarTitle
        self.event = event
        self.body = body
        self.scope = scope
        self.reverting = reverting
    }
}

extension GoogleCalendars {
    static let queueSuffix = ".gcalq"
    private static let queueID = UUID(derivedFrom: "totality.calendar.google.queue")
    private static var queueName: String { queueID.uuidString.lowercased() + queueSuffix }

    public func queued() -> [QueuedGoogleChange] {
        guard let sealed = try? store.read(Self.queueName),
              let data = try? ContentCipher.open(sealed, key: rootKey.objectKey(for: Self.queueID, purpose: .googleCalendar), objectID: Self.queueID),
              let changes = try? JSONDecoder().decode([QueuedGoogleChange].self, from: data) else { return [] }
        return changes
    }

    private func saveQueue(_ changes: [QueuedGoogleChange]) throws {
        guard !isClosed else { throw CalendarError.closed }
        if changes.isEmpty {
            try store.delete(Self.queueName)
            return
        }
        let sealed = try ContentCipher.seal(
            JSONEncoder().encode(changes), key: rootKey.objectKey(for: Self.queueID, purpose: .googleCalendar), objectID: Self.queueID
        )
        try store.write(sealed, as: Self.queueName)
    }

    /// The newest choice for an event replaces the one still waiting for it.
    public func enqueue(_ change: QueuedGoogleChange) throws {
        var changes = queued().filter {
            change.event == nil || $0.event?.id != change.event?.id || $0.calendar != change.calendar || $0.account != change.account
        }
        changes.append(change)
        try saveQueue(changes)
    }

    public func discard(_ id: UUID) {
        try? saveQueue(queued().filter { $0.id != id })
    }

    func discardQueued(account: String) {
        try? saveQueue(queued().filter { $0.account != account })
    }

    /// Sends what's waiting, oldest first. Each is checked again, for who owns the calendar and for the
    /// event's version, before anything goes. `retrying` also tries one that had stopped.
    public func sendQueued(retrying: UUID? = nil) async {
        guard !isSendingQueue else { return }
        isSendingQueue = true
        defer { isSendingQueue = false }
        for change in queued() where change.problem == nil || change.id == retrying {
            // Cancelled or replaced while an earlier one was going.
            guard queued().contains(where: { $0.id == change.id }) else { continue }
            do {
                // Reads the calendar list and events again, so ownership and versions are today's.
                let fresh = try await sync(change.account)
                guard let calendar = fresh.calendars.first(where: { $0.id == change.calendar }), calendar.info.isOwned else {
                    stop(change.id, "You no longer own that calendar, so this wasn't sent.")
                    continue
                }
                var agreed = change
                if change.id == retrying, let asked = change.asked { agreed.reverting = asked }
                try await perform(agreed, in: calendar)
                discard(change.id)
                _ = try? await sync(change.account)
            } catch {
                let problem = GoogleCalendarProblem.from(error)
                if problem == .offline || problem == .unreachable { return }
                if case .laterChanged(let count) = problem {
                    stop(change.id, problem.message, asked: count)
                    continue
                }
                stop(change.id, problem == .changedOnGoogle ? "Changed in Google Calendar, so this wasn't sent." : problem.message)
            }
        }
    }

    private func stop(_ id: UUID, _ problem: String, asked: Int? = nil) {
        var changes = queued()
        guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
        changes[index].problem = problem
        changes[index].asked = asked
        try? saveQueue(changes)
    }

    private func perform(_ change: QueuedGoogleChange, in calendar: GoogleCalendarState) async throws {
        if change.kind == .create {
            guard let body = change.body else { return }
            try await create(body, in: GoogleTarget(account: change.account, calendar: change.calendar, title: change.calendarTitle), id: change.id)
            return
        }
        guard let event = change.event else { return }
        if change.scope == .thisOccurrence, let now = calendar.events[event.id], now.etag != event.etag {
            throw GoogleCalendarProblem.changedOnGoogle
        }
        let key = GoogleEventKey(
            account: change.account, calendar: change.calendar, calendarTitle: change.calendarTitle, event: event,
            canEdit: true, canAllowEditing: false
        )
        if change.kind == .delete {
            try await delete(key, scope: change.scope)
        } else if let body = change.body {
            try await update(key, with: body, scope: change.scope, reverting: change.reverting ?? 0)
        }
    }
}
