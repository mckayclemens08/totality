import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

private extension Crew {
    /// The app's own load and handover work, twice over.
    func settle(_ name: String) async {
        let model = phone(name)
        model.copyDelay = .zero
        for _ in 0..<2 {
            await model.load()
            await model.docLevelsTask?.value
            await model.settleRoles()
            await model.moveGroups()
            await model.poolTopUpTask?.value
            await model.docLevelsTask?.value
        }
    }

    func offer(to name: String) async throws {
        rooms.hidesRedacted = true
        rooms.hidesEarlierPosts = true
        await settle("mckay")
        #expect(await phone("mckay").handOver(try group("mckay"), to: try member(name, on: "mckay")))
        await phone(name).load()
    }

    func owners(on name: String) async -> [String] {
        await settle(name)
        return (phones[name]?.groups ?? []).flatMap { $0.members.filter { $0.role == .owner }.map(\.username) }
    }

    /// Everything on the server that an action could change.
    func server() -> [String] {
        rooms.rooms.map { id, room in
            "\(id) \(room.levels.sorted { $0.key < $1.key }) \(room.joined.sorted()) \(room.invited.sorted()) \(room.timeline.count)"
        }.sorted()
    }

    func everyRoomHolds(_ expected: Set<String>) -> Bool {
        rooms.rooms.values.allSatisfy { $0.joined.union($0.invited).isSubset(of: expected) }
    }

    func use(_ pages: FakePagesServer, _ listings: FakeListings, on name: String) {
        phone(name).groupPages = ListingPages(pages: FakePages(server: pages, me: name), store: listings)
    }
}

@MainActor
private final class Lines: GroupTranscript {
    var lines: [String: [TranscriptLine]] = [:]
    var asked: [String] = []
    var cancels = false
    var fails = false
    func scan(channel: String, limit: Int, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        asked.append(channel)
        if cancels { throw CancellationError() }
        try await receive(lines[channel] ?? [])
        if fails { throw SharedRoomError.failed("Lost the connection.") }
    }
}

@MainActor
@Suite("Owner actions from two phones", .serialized)
struct OwnershipTests {
    // MARK: 1. Handover

    @Test func aDeclineLeavesOneOwner() async throws {
        let crew = try await Crew()
        try await crew.offer(to: "dana")
        #expect(await crew.phone("dana").answerHandover(false, in: try crew.group("dana")))
        #expect(await crew.owners(on: "mckay") == ["mckay"])
        #expect(await crew.owners(on: "sam") == ["mckay"])
    }

    @Test func leavingOrBeingRemovedBeforeAcceptingLeavesOneOwner() async throws {
        for removed in [false, true] {
            let crew = try await Crew()
            try await crew.offer(to: "dana")
            let shown = try crew.group("dana")
            if removed {
                await crew.settle("mckay")
                #expect(await crew.phone("mckay").remove(try crew.member("dana", on: "mckay"), from: try crew.group("mckay")))
            } else {
                #expect(await crew.phone("dana").leave(shown))
            }
            // Their screen still asks them.
            #expect(await crew.phone("dana").answerHandover(true, in: shown) == false)
            #expect(await crew.owners(on: "sam") == ["mckay"])
            #expect(await crew.owners(on: "mckay") == ["mckay"])
            // The owner isn't stuck: they call it off and ask someone else.
            #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
            await crew.settle("mckay")
            #expect(crew.phone("mckay").canHandOver(try crew.group("mckay")))
        }
    }

    @Test func leavingAfterAcceptingLeavesOneOwner() async throws {
        let crew = try await Crew()
        try await crew.offer(to: "dana")
        #expect(await crew.phone("dana").answerHandover(true, in: try crew.group("dana")))
        #expect(await crew.phone("dana").leave(try crew.group("dana")))
        await crew.settle("mckay")
        #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
        #expect(await crew.owners(on: "mckay") == ["mckay"])
        #expect(await crew.owners(on: "sam") == ["mckay"])
    }

    @Test func anAcceptThatArrivesAfterTheCancelSaysSo() async throws {
        let crew = try await Crew()
        try await crew.offer(to: "dana")
        let stale = try crew.group("dana")
        #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
        #expect(await crew.phone("dana").answerHandover(true, in: stale) == false)
        for name in ["dana", "mckay", "dana", "sam"] { await crew.settle(name) }
        #expect(await crew.owners(on: "sam") == ["mckay"])
        #expect(await crew.owners(on: "mckay") == ["mckay"])
    }

    @Test func aCancelFromAScreenThatHasntSeenTheAcceptStillStopsIt() async throws {
        let crew = try await Crew()
        try await crew.offer(to: "dana")
        await crew.settle("mckay")
        let stale = try crew.group("mckay")
        #expect(await crew.phone("dana").answerHandover(true, in: try crew.group("dana")))
        #expect(await crew.phone("mckay").cancelHandover(in: stale))
        for name in ["dana", "mckay", "dana", "sam"] { await crew.settle(name) }
        #expect(await crew.owners(on: "sam") == ["mckay"])
        #expect(await crew.owners(on: "dana") == ["mckay"])
    }

    @Test func aCancelAfterItFinishedSaysSoAndThereIsStillOneOwner() async throws {
        let crew = try await Crew()
        try await crew.offer(to: "dana")
        await crew.settle("mckay")
        let stale = try crew.group("mckay")
        #expect(await crew.phone("dana").answerHandover(true, in: try crew.group("dana")))
        for name in ["mckay", "dana"] { await crew.settle(name) }
        #expect(await crew.phone("mckay").cancelHandover(in: stale) == false)
        for name in ["mckay", "dana", "sam", "leo"] { await crew.settle(name) }
        for name in ["mckay", "dana", "sam"] { #expect(await crew.owners(on: name) == ["dana"], "\(name)") }
    }

    // MARK: 2. A role taken away, and a screen that hasn't heard

    @Test func aFormerAdminsStaleScreenChangesNothing() async throws {
        let crew = try await Crew()
        let pages = FakePagesServer(), listings = FakeListings()
        for name in ["mckay", "dana"] { crew.use(pages, listings, on: name) }
        #expect(await crew.phone("mckay").turnOnArticles(in: try crew.group("mckay")))
        await crew.open("dana")
        let stale = try crew.group("dana")
        let channel = try #require(stale.channels.first { $0.name == "gear" })
        let sam = try crew.member("sam", on: "dana")
        #expect(await crew.phone("mckay").setRole(.member, for: try crew.member("dana", on: "mckay"), in: try crew.group("mckay")))
        let model = crew.phone("dana")
        let before = crew.server(), asked = await pages.changes
        let tries: [(String, @MainActor () async -> Bool)] = [
            ("name", { await model.update(stale, name: "Mine now", showStatus: false) }),
            ("add channel", { await model.addChannel("extra", to: stale) }),
            ("rename channel", { await model.renameChannel(channel, to: "other", in: stale) }),
            ("delete channel", { await model.deleteChannel(channel, in: stale) }),
            ("invite", { await model.invite("eve", as: .member, to: stale) }),
            ("role", { await model.setRole(.guest, for: sam, in: stale) }),
            ("remove", { await model.remove(sam, from: stale) }),
            ("delete group", { await model.deleteGroup(stale) }),
            ("hand over", { await model.handOver(stale, to: sam) }),
            ("cancel handover", { await model.cancelHandover(in: stale) }),
            ("doc default", { await model.setDocDefault(.view, in: stale) }),
            ("articles off", { await model.turnOffArticles(in: stale) }),
            ("publisher", { await model.setMayPublish(sam, true, in: stale) }),
            ("public on", { await model.turnOnPublic(stale) }),
            ("export", { (try? await model.exportGroup(stale, includeDocs: true, includeChat: true) { _, _ in }) != nil }),
        ]
        for (name, attempt) in tries {
            #expect(await attempt() == false, "\(name)")
            #expect(crew.server() == before, "\(name)")
        }
        #expect(await pages.changes == asked)
    }

    // MARK: 3. A delete that stops halfway

    @Test func retryFinishesADeleteThatStoppedAtAChannel() async throws {
        let crew = try await Crew()
        let gear = try crew.channel("gear")
        let group = try crew.group("mckay")
        crew.rooms.failKick = [gear]
        #expect(await crew.phone("mckay").deleteGroup(group) == false)
        // Nobody is out of the group itself while a channel still holds them.
        #expect(crew.isIn("sam", crew.room))
        crew.rooms.failKick = []
        #expect(await crew.phone("mckay").deleteGroup(group))
        #expect(crew.everyRoomHolds([]))
    }

    @Test func retryFinishesADeleteEvenAfterTheAppWasClosed() async throws {
        for stuck in ["budget", "gear", ""] {
            let crew = try await Crew()
            _ = try await crew.makeDoc()
            let group = try crew.group("mckay")
            let room = stuck.isEmpty ? crew.room : try crew.channel(stuck)
            crew.rooms.failLeave = [room]
            #expect(await crew.phone("mckay").deleteGroup(group) == false, "\(stuck)")
            crew.rooms.failLeave = []
            crew.phones["mckay"] = nil
            let again = await crew.open("mckay")
            #expect(await again.deleteGroup(try crew.group("mckay")), "\(stuck): \(again.notice ?? "")")
            #expect(crew.everyRoomHolds([]), "\(stuck)")
        }
    }

    // MARK: 4. Exports

    private func leftBehind(_ name: String) -> [String] {
        let all = FileManager.default.enumerator(atPath: GroupsModel.exportsDirectory.path)?.allObjects as? [String] ?? []
        return all.filter { $0.hasSuffix(name + ".zip") }
    }

    @Test func aCancelledOrFailedExportLeavesNoFile() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let lines = Lines()
        owner.transcript = lines
        let name = "Export \(UUID().uuidString.prefix(8))"
        let room = try #require(await owner.create(name: name, template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let general = try #require(owner.channels(of: group).first)
        lines.lines[general.room] = [TranscriptLine(room: general.room, event: "$1", text: "Hi", sender: "mckay", date: .now, thread: nil)]
        lines.cancels = true
        await #expect(throws: CancellationError.self) { try await owner.exportGroup(group, includeDocs: false, includeChat: true) { _, _ in } }
        #expect(leftBehind(name).isEmpty)
        lines.cancels = false
        lines.lines = [:]
        lines.fails = true
        await #expect(throws: GroupExportError.nothingReadable) { try await owner.exportGroup(group, includeDocs: false, includeChat: true) { _, _ in } }
        #expect(leftBehind(name).isEmpty)
    }

    @Test func anExportReadsOnlyChannelsThisPersonIsIn() async throws {
        let crew = try await Crew()
        let gear = try crew.channel("gear"), budget = try crew.channel("budget")
        let model = await crew.open("dana")
        let lines = Lines()
        model.transcript = lines
        for room in [gear, budget] {
            lines.lines[room] = [TranscriptLine(room: room, event: "$" + room, text: "Hi", sender: "mckay", date: .now, thread: nil)]
        }
        // Taken out of one channel: what the phone still has of it stays out of the export.
        crew.rooms.rooms[gear]?.joined.remove("dana")
        _ = try await model.exportGroup(try crew.group("dana"), includeDocs: false, includeChat: true) { _, _ in }
        #expect(lines.asked.contains(budget) && !lines.asked.contains(gear))
        GroupsModel.removeUnsavedExports()
    }

    // MARK: Ruling 36

    @Test func someoneRemovedFromTheGroupIsTakenOffThePublishers() async throws {
        let crew = try await Crew()
        let pages = FakePagesServer(), listings = FakeListings()
        crew.use(pages, listings, on: "mckay")
        let owner = crew.phone("mckay")
        #expect(await owner.turnOnPublic(try crew.group("mckay")))
        await crew.open("mckay")
        #expect(await owner.turnOnArticles(in: try crew.group("mckay")))
        #expect(await owner.setMayPublish(try crew.member("dana", on: "mckay"), true, in: try crew.group("mckay")))
        #expect(await pages.pages.values.first?.publishers == ["dana"])
        #expect(await owner.remove(try crew.member("dana", on: "mckay"), from: try crew.group("mckay")))
        await owner.settlePages()
        #expect(await pages.pages.values.first?.publishers == [])
    }

    // MARK: Public groups

    @Test func aRevokedOrExpiredLinkComesOffTheListingAndIsRetried() async throws {
        let crew = try await Crew()
        let pages = FakePagesServer(), listings = FakeListings()
        crew.use(pages, listings, on: "mckay")
        let owner = crew.phone("mckay")
        #expect(await owner.turnOnPublic(try crew.group("mckay")))
        let link = InviteLink.generate().urlString
        #expect(await owner.setPublicLink(link, of: try crew.group("mckay")))
        let page = try #require(try crew.group("mckay").articlesPage)
        owner.attachedLinks[page.uuidString] = ["one", String(Date.now.timeIntervalSince1970 + 3600)]
        await owner.settleLinks()
        #expect(await listings.listed[page]?.inviteLink == link)
        await listings.setOffline(true)
        await owner.linkRevoked("one", in: try crew.group("mckay"))
        #expect(await listings.listed[page]?.inviteLink == link)
        await listings.setOffline(false)
        await owner.settleListings()
        #expect(await listings.listed[page]?.inviteLink == nil)
        #expect(owner.attachedLinks[page.uuidString] == nil)
        // And when it simply runs out.
        #expect(await owner.setPublicLink(link, of: try crew.group("mckay")))
        owner.attachedLinks[page.uuidString] = ["two", String(Date.now.timeIntervalSince1970 + 60)]
        await owner.settleLinks(now: .now + 120)
        #expect(await listings.listed[page]?.inviteLink == nil)
    }

    @Test func aGroupThatWasOnlyListedIsNeverToldAboutArticles() async throws {
        for offline in [false, true] {
            let crew = try await Crew()
            let pages = FakePagesServer(), listings = FakeListings()
            crew.use(pages, listings, on: "mckay")
            let owner = crew.phone("mckay")
            #expect(await owner.turnOnPublic(try crew.group("mckay")))
            if offline { await pages.go(offline: true); await listings.setOffline(true) }
            else { await pages.go(offline: true) }
            #expect(await owner.deleteGroup(try crew.group("mckay")) == false)
            let said = try #require(owner.notice)
            #expect(!said.contains("article"), "\(said)")
            #expect(said.contains("couldn’t be taken down"))
        }
    }
}
