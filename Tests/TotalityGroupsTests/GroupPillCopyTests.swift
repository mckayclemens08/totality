import Foundation
import Testing
@testable import TotalityGroups

@Suite("GroupPillCopy")
struct GroupPillCopyTests {
    @Test("Saved group pills preserve exact room ID, name, order, and unread count")
    func roundTripPreservesOrderAndCounts() throws {
        let pills = [
            GroupPillCopy(room: "!book:example.org", name: "Book club", unread: 2),
            GroupPillCopy(room: "!canyon:example.org", name: "Canyon weekend", unread: 0),
        ]
        let decoded = try JSONDecoder().decode([GroupPillCopy].self, from: JSONEncoder().encode(pills))
        #expect(decoded.map(\.room) == ["!book:example.org", "!canyon:example.org"])
        #expect(decoded.map(\.name) == ["Book club", "Canyon weekend"])
        #expect(decoded.map(\.unread) == [2, 0])
    }

    @Test("Incomplete refresh preserves unresolved saved pills while removing deliberately left and hidden groups")
    func mergedHomePillsHandlesIncompleteAndRemovals() {
        let book = GroupPillCopy(room: "!book:example.org", name: "Book club", unread: 2)
        let canyon = GroupPillCopy(room: "!canyon:example.org", name: "Canyon weekend", unread: 1)
        let left = GroupPillCopy(room: "!left:example.org", name: "Old group", unread: 0)
        let hidden = GroupPillCopy(room: "!hidden:example.org", name: "Hidden group", unread: 3)

        let merged = GroupsModel.mergedHomePills(
            live: [book],
            saved: [book, canyon, left, hidden],
            unresolvedRooms: ["!canyon:example.org", "!hidden:example.org"],
            hiddenRooms: ["!hidden:example.org"]
        )
        #expect(merged.map(\.room) == ["!book:example.org", "!canyon:example.org"])
        #expect(merged[1].unread == 1)
    }
}
