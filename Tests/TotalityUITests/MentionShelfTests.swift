import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite("@ suggestions")
struct MentionShelfTests {
    private static func item(_ title: String, _ module: ModuleID, _ kind: ContentKind) -> MentionItem {
        MentionItem(mention: .item(module: module, kind: kind, id: UUID(), title: title), detail: "")
    }

    private static let thousand: [MentionItem] = (0..<1000).map { n in
        switch n % 3 {
        case 0: item("Trip notes \(n)", .reader, .note)
        case 1: item("Trip task \(n)", .tasks, .task)
        default: item("Trip event \(n)", .calendar, .event)
        }
    }

    @Test("A thousand things are looked through well within 150 ms, three of each kind")
    func fast() async {
        let shelf = MentionShelf()
        let clock = ContinuousClock()
        var found: [MentionItem] = []
        let first = await clock.measure { found = await shelf.matching("trip", owner: "a") { Self.thousand } }
        let next = await clock.measure { found = await shelf.matching("trip e", owner: "a") { Self.thousand } }
        #expect(first < .milliseconds(150))
        #expect(next < .milliseconds(150))
        #expect(found.count == 3 && found.allSatisfy(\.isEvent))
        let all = MentionShelf.matches("trip", in: Self.thousand)
        #expect(all.filter(\.isTask).count == 3 && all.filter(\.isEvent).count == 3 && all.count == 9)
    }

    @Test("Another account never sees the names kept for the last one")
    func accounts() async {
        let shelf = MentionShelf()
        _ = await shelf.matching("trip", owner: "a") { Self.thousand }
        let other = await shelf.matching("trip", owner: "b") { [] }
        #expect(other.isEmpty)
    }

    @Test("An event is mentioned by the same ID every time, and a refusal names nothing")
    func events() {
        #expect(MentionText.eventID(for: "google_abc") == MentionText.eventID(for: "google_abc"))
        #expect(MentionText.eventID(for: "google_abc") != MentionText.eventID(for: "google_abd"))
        let own = UUID()
        #expect(MentionText.eventID(for: own.uuidString) == own)
        #expect(!MentionText.cannotOpen.contains("“"))
    }
}
