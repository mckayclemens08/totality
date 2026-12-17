import Foundation
import TotalityCore

/// Changes Ask Totality makes after the person approves them. Only single, non-repeating events
/// that Ask is allowed to see; invites and booked appointments stay with their own flows.
extension CalendarModel {
    private func askOccurrence(_ id: UUID) -> EventOccurrence? {
        guard let event = events.first(where: { $0.id == id }), event.isAvailableToAsk, event.repeatRule == nil else {
            return nil
        }
        return EventOccurrence(event: event, start: event.start, end: event.end)
    }

    /// Whether Ask may move or delete this event.
    public func canAskChange(_ id: UUID) -> Bool { askOccurrence(id) != nil }

    /// Moves the event to start at `start`, keeping its length. Returns the old start for Undo.
    /// With `expecting`, it refuses if the event no longer starts then, so a stale plan never applies.
    public func moveForAsk(_ id: UUID, to start: Date, expecting: Date? = nil) async -> Date? {
        guard let occurrence = askOccurrence(id) else { return nil }
        if let expecting, abs(occurrence.start.timeIntervalSince(expecting)) > 1 { return nil }
        var draft = draft(for: occurrence)
        let length = draft.end.timeIntervalSince(draft.start)
        draft.start = start
        draft.end = start.addingTimeInterval(max(length, 0))
        return await update(occurrence, with: draft, scope: .allOccurrences) ? occurrence.start : nil
    }

    /// Deletes the event. Returns false when it couldn't be found or Ask can't change it.
    public func deleteForAsk(_ id: UUID) async -> Bool {
        guard let occurrence = askOccurrence(id) else { return false }
        await delete(occurrence, scope: .allOccurrences)
        return !events.contains { $0.id == id }
    }

    /// Adds a one-hour event and returns its ID, so Undo can remove it.
    public func createForAsk(title: String, start: Date) async -> UUID? {
        await create(title: title, start: start, end: start.addingTimeInterval(3600))
    }

    private func create(title: String, start: Date, end: Date) async -> UUID? {
        let before = Set(events.map(\.id))
        var draft = EventDraft(start: start, end: end)
        draft.title = title
        guard await create(draft) else { return nil }
        return events.first { !before.contains($0.id) && $0.start == start }?.id
    }
}

/// Trips from Hiking's templates land here, through the app.
extension CalendarModel: EventMaker {
    /// Saved is enough: the new event may fall outside the days loaded, so its ID isn't looked up.
    public func makeEvent(_ plan: EventPlan) async throws {
        var draft = EventDraft(start: plan.start, end: plan.end)
        draft.title = plan.title
        draft.location = plan.location
        draft.notes = plan.notes
        let earlier = notice
        guard await create(draft) else {
            // Hiking says what failed; the Calendar shouldn't show it later out of context.
            notice = earlier
            throw EventMakingError.notSaved
        }
    }
}
