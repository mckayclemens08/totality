import Foundation
import TotalityCore

extension CalendarModel: AlertOpening {
    nonisolated public var module: ModuleID { .calendar }

    /// Single alert opener for Calendar (HOME-18, AlertRouter).
    /// Resolves canonical `own-UUID-timestamp`, legacy bare UUID-timestamp, and `device-` Google events.
    /// Never publishes `requestedHit` on `.notHere` so Close cancels cleanly.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard phase == .ready else { return .notHere }
        if target.kind == "day", let seconds = Double(target.item) {
            self.request(.day(CalendarDay(Date(timeIntervalSince1970: seconds), in: display)))
            return .opened
        }
        guard !target.item.isEmpty else { return .gone("This event is no longer here.") }
        let normalized = Self.normalizeAlertID(target.item)
        guard let cut = target.item.lastIndex(of: "-"),
              let seconds = Double(target.item[target.item.index(after: cut)...]) else {
            return .gone("This event is no longer here.")
        }
        let date = Date(timeIntervalSince1970: seconds)
        let candidateHit = SearchHit(module: .calendar, itemID: normalized, title: "", date: date)

        if normalized.hasPrefix("own-") {
            if let uuid = OccurrenceOrigin(entryID: normalized)?.eventID,
               deletedEventIDs.contains(uuid) {
                return .gone("This event was deleted.")
            }
            if let entry = entryForAsk(normalized), let entryDate = entry.linkedDate(in: display) {
                requestedHit = candidateHit
                select(CalendarDay(entryDate, in: display))
                return .opened
            }
            let day = CalendarDay(date, in: display)
            if entries(on: day).contains(where: { $0.id == normalized })
                || ownConnection(normalized).entry != nil {
                requestedHit = candidateHit
                select(day)
                return .opened
            }
            if unreadable == 0, ownConnection(normalized).availability == .missing, !events.isEmpty {
                return .gone("This event was deleted.")
            }
            return .notHere
        }

        if normalized.hasPrefix("device-google-") {
            let cached = cachedGoogleConnection(normalized)
            if let entry = cached.entry, let entryDate = entry.linkedDate(in: display) {
                requestedHit = candidateHit
                select(CalendarDay(entryDate, in: display))
                return .opened
            }
            if cached.availability == .missing {
                return .gone("This event was deleted.")
            }
            let live = await currentGoogleConnection(normalized)
            if let entry = live.entry, let entryDate = entry.linkedDate(in: display) {
                requestedHit = candidateHit
                select(CalendarDay(entryDate, in: display))
                return .opened
            }
            if live.availability == .missing {
                return .gone("This event was deleted.")
            }
            return .notHere
        }

        if normalized.hasPrefix("device-"), devices.access() == .denied {
            return .gone("Calendar access is turned off.")
        }
        return .notHere
    }

    private static func normalizeAlertID(_ item: String) -> String {
        guard let cut = item.lastIndex(of: "-") else { return item }
        let base = String(item[..<cut])
        if item.hasPrefix("own-") { return item }
        if item.hasPrefix("device-") { return base }
        if item.hasPrefix("google:") { return "device-" + base }
        if item.hasPrefix("group:") { return item }
        if UUID(uuidString: base) != nil { return "own-" + item }
        return "device-" + base
    }
}
