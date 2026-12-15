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
