import Foundation
import TotalityCore

extension CalendarModel: AlertOpening {
    nonisolated public var module: ModuleID { .calendar }

    /// Single alert opener for Calendar (HOME-18, AlertRouter).
    /// Resolves canonical `own-UUID-timestamp`, legacy bare UUID-timestamp, and `device-` Google events.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard phase == .ready else { return .notHere }
        if target.kind == "day", let seconds = Double(target.item) {
            self.request(.day(CalendarDay(Date(timeIntervalSince1970: seconds), in: display)))
            return .opened
        }
        guard !target.item.isEmpty else { return .gone("This event is no longer here.") }
        requestAlertTarget(target.item)
        guard let hit = requestedHit else { return .gone("This event is no longer here.") }

        if hit.itemID.hasPrefix("own-") {
            if let uuid = OccurrenceOrigin(entryID: hit.itemID)?.eventID,
               deletedEventIDs.contains(uuid) {
                requestedHit = nil
                return .gone("This event was deleted.")
            }
            if let entry = entryForAsk(hit.itemID), let date = entry.linkedDate(in: display) {
                select(CalendarDay(date, in: display))
                return .opened
            }
            if let date = hit.date {
                let day = CalendarDay(date, in: display)
                select(day)
                if entries(on: day).contains(where: { $0.id == hit.itemID })
                    || ownConnection(hit.itemID).entry != nil {
                    return .opened
                }
            }
            if unreadable == 0, ownConnection(hit.itemID).availability == .missing, !events.isEmpty {
                requestedHit = nil
                return .gone("This event was deleted.")
            }
            return .notHere
        }

        if let entry = cachedGoogleConnection(hit.itemID).entry, let date = entry.linkedDate(in: display) {
            select(CalendarDay(date, in: display))
            return .opened
        }
        if hit.itemID.hasPrefix("device-"), devices.access() == .denied {
            requestedHit = nil
            return .gone("Calendar access is turned off.")
        }
        return .notHere
    }
}
