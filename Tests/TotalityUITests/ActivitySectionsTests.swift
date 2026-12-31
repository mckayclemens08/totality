import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@MainActor
@Suite struct ActivitySectionsTests {
    @Test func splitByDay() {
        let now = Date()
        let entries = [0.0, 3, 10].enumerated().map { index, days in
            ActivityLog.Entry(id: "\(index)", module: .social, kind: "like", title: "", body: "",
                              target: NotificationTarget(module: .social, kind: "post", item: "p"), date: now.addingTimeInterval(-days * 86_400))
        }
        #expect(ActivitySections.group(entries, now: now).map(\.title) == ["Today", "This week", "Earlier"])
    }
}

@MainActor
@Suite struct ActivityRowTests {
    private func entry(_ module: ModuleID, _ kind: String, person: String? = nil) -> ActivityLog.Entry {
        ActivityLog.Entry(id: "1", module: module, kind: kind, title: "", body: "",
                          target: NotificationTarget(module: module, kind: kind, item: "priya_nair"), date: Date(), person: person)
    }

    @Test func aFaceOnlyWhenItsAboutAPerson() {
        #expect(ActivityView.person(of: entry(.social, "like", person: "ana_reyes")) == "ana_reyes")
        #expect(ActivityView.person(of: entry(.social, "request")) == "priya_nair")
        #expect(ActivityView.person(of: entry(.social, "profile")) == "priya_nair")
        #expect(ActivityView.person(of: entry(.social, "post")) == nil)
        #expect(ActivityView.person(of: entry(.messages, "profile")) == nil)
    }

    @Test func whoItsAboutIsKeptAndOlderEntriesStillOpen() throws {
        let kept = try JSONDecoder().decode(ActivityLog.Entry.self, from: JSONEncoder().encode(entry(.social, "like", person: "ana_reyes")))
        #expect(kept.person == "ana_reyes")
        let old = try JSONDecoder().decode(ActivityLog.Entry.self, from: JSONEncoder().encode(entry(.social, "like")))
        #expect(old.person == nil)
        let log = ActivityLog(directory: nil)
        log.activate(owner: "me")
        log.recordDelivered(id: "m", title: "t", body: "", target: NotificationTarget(module: .messages, kind: "room", item: "r"),
                            kind: "mention", date: Date(), person: "sam_okafor")
        #expect(log.entries.first?.person == "sam_okafor")
    }

    @Test func modulePillsCarryAnIcon() {
        #expect(ActivityView.pillIcon(.all) == nil)
        #expect(ActivityView.pillIcon(.mentions) == nil)
        #expect(ActivityView.pillIcon(.module(.social)) == "heart")
        #expect(ActivityView.pillIcon(.module(.messages)) == "bubble.left")
    }
}
