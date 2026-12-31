import Testing
@testable import TotalityTasks

/// Two people and one room: the owner changes what the other one may do while their screen is still open.
@MainActor
struct DatabaseRightsTests {
    private final class Room {
        var level: Int? = 75
    }

    @Test func someoneWhoLostEditingCannotOpenTheFormToThePublic() async {
        let room = Room()
        let ask: @MainActor @Sendable () async -> Int? = { room.level }
        #expect(await DatabaseRights.openForm(ask) == nil)
        room.level = 0
        #expect(await DatabaseRights.openForm(ask) != nil)
    }

    @Test func someoneNoLongerAnAdminCannotPublishTheDatabase() async {
        let room = Room()
        let ask: @MainActor @Sendable () async -> Int? = { room.level }
        #expect(await DatabaseRights.publishPage(ask) == nil)
        room.level = 50
        #expect(await DatabaseRights.publishPage(ask) != nil)
        #expect(await DatabaseRights.openForm(ask) == nil)
    }
}
