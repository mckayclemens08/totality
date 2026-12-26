import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

@Suite("Stage 1 calendar alerts")
struct Stage1AlertsTests {
    @Test("Calendar reminders use canonical own- prefix and normalize legacy IDs (alerts-check cause 5)")
    @MainActor
    func calendarReminderIDNormalization() throws {
        let now = Dates.date(2026, 10, 15, 8)
        var event = Dates.event(Dates.date(2026, 10, 16, 9), title: "Lunch")
        event.alerts = [15]
        let planned = ReminderPlanner.plan(for: [event], now: now, display: Dates.calendar())
        #expect(planned.first?.openItem?.hasPrefix("own-") == true)

        let model = CalendarModel(
            vault: CalendarVault(store: MemoryBlobs(), rootKey: try ContentRootKey.generate()),
            devices: FakeDevices(),
            reminders: FakeReminders(),
            display: Dates.calendar(),
            defaults: UserDefaults(suiteName: "Stage1.calendar.\(UUID().uuidString)")!,
            now: { now }
        )
        let rawUUID = UUID()
        let ts = Int(Date(timeIntervalSince1970: 1_750_000_000).timeIntervalSince1970)
        model.requestAlertTarget("\(rawUUID.uuidString)-\(ts)")
        #expect(model.requestedHit?.itemID == "own-\(rawUUID.uuidString)-\(ts)")
    }
}
