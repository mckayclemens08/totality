import Foundation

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
    public func moveForAsk(_ id: UUID, to start: Date) async -> Date? {
        guard let occurrence = askOccurrence(id) else { return nil }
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
}
