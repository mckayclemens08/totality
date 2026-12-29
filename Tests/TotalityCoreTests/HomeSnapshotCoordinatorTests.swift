import Foundation
import Testing
@testable import TotalityCore

@Suite("HomeSnapshotCoordinator (Closing 48)")
struct HomeSnapshotCoordinatorTests {
    private struct FakeHomeCopy: Equatable, Sendable {
        var groupPills: [String] = []
        var reader: String?
        var messages: String?
        var calendar: String?
        var tasks: String?
        var mail: String?
        var social: String?
        var weather: String?
        var hiking: String?
        var health: String?
        var musicCover: Data?
        var news: String?
        var clockTimerEnd: Date?
    }

    @MainActor
    @Test("Changing every module's copy (pills, timer, music cover, and all other tiles) schedules one debounced save, skips unchanged copies, and flushes immediately")
    func savesEveryModuleChangeAndFlushes() async {
        var saved: [FakeHomeCopy] = []
        let coordinator = HomeSnapshotCoordinator<FakeHomeCopy>(delay: .milliseconds(40)) { snapshot in
            saved.append(snapshot)
        }
        let initial = FakeHomeCopy(groupPills: ["Book club", "Canyon"])
        coordinator.setInitial(initial)

        // Unchanged copy must not trigger a save.
        coordinator.update(initial)
        try? await Task.sleep(for: .milliseconds(70))
        #expect(saved.isEmpty)

        // Reorder / hide / empty group pills.
        var copy = initial
        copy.groupPills = ["Canyon", "Book club"]
        coordinator.update(copy)
        copy.groupPills = []
        coordinator.update(copy)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(saved.count == 1)
        #expect(saved.last?.groupPills == [])

        // Update every remaining module copy and flush immediately (simulating app entering background).
        copy.reader = "Page 41 of 114"
        copy.messages = "Dana"
        copy.calendar = "Dentist"
        copy.tasks = "1 of 4"
        copy.mail = "Permit approved"
        copy.social = "Ana Reyes"
        copy.weather = "41°"
        copy.hiking = "Lake Blanche"
        copy.health = "760"
        copy.musicCover = Data([0xFF, 0xD8, 0xFF])
        copy.news = "First big storm"
        copy.clockTimerEnd = Date(timeIntervalSince1970: 1_800_000_000)
        coordinator.update(copy)
        await coordinator.flush()

        #expect(saved.count == 2)
        #expect(saved.last == copy)

        // Flushing again with no new changes is a no-op.
        await coordinator.flush()
        #expect(saved.count == 2)
    }

    @MainActor
    @Test("Reset clears saved baseline so the next account always saves its own first snapshot")
    func resetClearsBaseline() async {
        var saved: [FakeHomeCopy] = []
        let coordinator = HomeSnapshotCoordinator<FakeHomeCopy>(delay: .milliseconds(40)) { snapshot in
            saved.append(snapshot)
        }
        let copy = FakeHomeCopy(groupPills: ["Crew"])
        coordinator.setInitial(copy)
        coordinator.reset()
        coordinator.update(copy)
        await coordinator.flush()
        #expect(saved == [copy])
    }

    @Test("Populated Mail and Messages with zero unread stay visible in saved Home glances while empty inboxes stay quiet")
    func normalizesReadConversationsForSavedHome() {
        let target = NotificationTarget(module: .mail, kind: "thread", item: "t1")
        let readInbox = ModuleGlance(lines: ["Uinta Ranger District"], isQuiet: true, lineTargets: [target])
        let normalized = HomeGlanceNormalization.conversation(readInbox, isReady: true, hasRows: true)
        #expect(normalized?.isQuiet == false)
        #expect(normalized?.lines == ["Uinta Ranger District"])
        #expect(normalized?.lineTargets == [target])

        let emptyInbox = HomeGlanceNormalization.conversation(
            ModuleGlance(lines: ["Your address is ready"], isQuiet: true),
            isReady: true,
            hasRows: false
        )
        #expect(emptyInbox?.isQuiet == true)

        let loadingInbox = HomeGlanceNormalization.conversation(readInbox, isReady: false, hasRows: true)
        #expect(loadingInbox?.isQuiet == true)
    }
}
