import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Totality's server for groups' pages, with the rules of `20261224000001_group_articles.sql` that a phone meets.
actor FakePagesServer {
    struct Page {
        var name: String
        var owner: String
        var binding: String
        var publishers: Set<String> = []
        var next: String?
        var nextBinding: String?
        var articles: [GroupPageArticle] = []
    }

    var pages: [UUID: Page] = [:]
    var offline = false
    /// Everything asked for that changes something, in order.
    var changes: [String] = []

    /// Somebody else's change, right after a phone next asks how a page stands.
    private var afterStatus: (@Sendable (inout Page) -> Void)?

    func afterNextStatus(_ change: @escaping @Sendable (inout Page) -> Void) { afterStatus = change }
    func go(offline: Bool) { self.offline = offline }
    func forget() { changes = [] }
    /// As many pages as one account can have.
    func fill(for me: String) { for _ in 0..<20 { pages[UUID()] = Page(name: "Another group", owner: me, binding: UUID().uuidString) } }

    func own(_ page: UUID, _ me: String) throws -> Page {
        if offline { throw GroupPageError.offline }
        guard let found = pages[page], found.owner == me else { throw GroupPageError.notAllowed }
        return found
    }

    func create(_ name: String, _ binding: String, _ me: String) throws -> UUID {
        if offline { throw GroupPageError.offline }
        let id = UUID()
        pages[id] = Page(name: name, owner: me, binding: binding)
        changes.append("create")
        return id
    }

    func change(_ page: UUID, _ me: String, _ what: String, _ work: (inout Page) -> Void) throws {
        var found = try own(page, me)
        work(&found)
        pages[page] = found
        changes.append(what)
    }

    func status(_ asked: [UUID], _ me: String) throws -> [UUID: GroupPageStatus] {
        if offline { throw GroupPageError.offline }
        var out: [UUID: GroupPageStatus] = [:]
        for id in asked {
            guard let page = pages[id] else { continue }
            out[id] = GroupPageStatus(id: id, name: page.name, isOwner: page.owner == me,
                                      mayPublish: page.owner == me || page.publishers.contains(me),
                                      nextOwner: page.owner == me ? page.next : nil, isOfferedToMe: page.next == me,
                                      binding: page.binding,
                                      offeredBinding: page.owner == me || page.next == me ? page.nextBinding : nil)
        }
        if let change = afterStatus {
            afterStatus = nil
            for id in asked { if var page = pages[id] { change(&page); pages[id] = page } }
        }
        return out
    }

    func articles(_ page: UUID) throws -> [GroupPageArticle] {
        if offline { throw GroupPageError.offline }
        return pages[page]?.articles ?? []
    }

    /// As the server does for an article: only someone who may publish at that moment.
    func publish(_ title: String, as page: UUID, by me: String) throws {
        guard let found = pages[page], found.owner == me || found.publishers.contains(me) else { throw ArticleRefusal.notAPublisher }
        pages[page]?.articles.append(GroupPageArticle(id: UUID(), title: title, handle: me, publishedAt: .now))
    }

    func takeDown(_ article: UUID, _ page: UUID, _ me: String) throws {
        if offline { throw GroupPageError.offline }
        guard let found = pages[page], found.owner == me || found.publishers.contains(me) else { throw GroupPageError.notAllowed }
        pages[page]?.articles.removeAll { $0.id == article }
    }

    func turnOff(_ page: UUID, _ me: String) throws {
        if offline { throw GroupPageError.offline }
        guard pages[page] != nil else { return }
        _ = try own(page, me)
        pages[page] = nil
        changes.append("turnOff")
    }

    func close(_ page: UUID, _ binding: String, _ me: String) throws -> Bool {
        if offline { throw GroupPageError.offline }
        guard let found = pages[page] else { return true }
        guard found.owner == me || found.publishers.contains(me), found.binding == binding else { throw GroupPageError.notAllowed }
        pages[page]?.articles = []
        if found.owner == me { pages[page] = nil }
        changes.append("close")
        return true
    }

    func accept(_ page: UUID, _ binding: String, _ me: String) throws {
        if offline { throw GroupPageError.offline }
        guard var found = pages[page] else { throw GroupPageError.notAllowed }
        if found.owner == me, found.binding == binding { return }
        guard found.next == me, found.nextBinding == binding else { throw GroupPageError.notAllowed }
        guard pages.values.filter({ $0.owner == me }).count < 20 else { throw GroupPageError.tooMany }
        found.publishers.insert(found.owner)
        found.publishers.remove(me)
        (found.owner, found.binding, found.next, found.nextBinding) = (me, found.nextBinding ?? "", nil, nil)
        pages[page] = found
        changes.append("accept")
    }
}

/// The server as one account sees it.
struct FakePages: GroupPageService {
    let server: FakePagesServer
    let me: String

    func create(name: String, binding: String) async throws -> UUID { try await server.create(name, binding, me) }
    func rename(_ page: UUID, to name: String) async throws {
        try await server.change(page, me, "rename") { $0.name = GroupPageName.clean(name) }
    }
    func setPublisher(_ handle: String, _ may: Bool, on page: UUID) async throws {
        try await server.change(page, me, may ? "add \(handle)" : "remove \(handle)") {
            if may { $0.publishers.insert(handle) } else { $0.publishers.remove(handle) }
        }
    }
    func publishers(of page: UUID) async throws -> [String] { try await server.own(page, me).publishers.sorted() }
    func status(of pages: [UUID]) async throws -> [UUID: GroupPageStatus] { try await server.status(pages, me) }
    func articles(of page: UUID) async throws -> [GroupPageArticle] { try await server.articles(page) }
    func takeDown(_ article: UUID, from page: UUID) async throws { try await server.takeDown(article, page, me) }
    func turnOff(_ page: UUID) async throws { try await server.turnOff(page, me) }
    func offer(_ page: UUID, to handle: String, binding: String) async throws {
        try await server.change(page, me, "offer \(handle)") { ($0.next, $0.nextBinding) = (handle, binding) }
    }
    func accept(_ page: UUID, binding: String) async throws { try await server.accept(page, binding, me) }
    func close(_ page: UUID, binding: String) async throws -> Bool { try await server.close(page, binding, me) }
    func standing(of article: UUID) async throws -> ArticleStanding? { nil }
}

private extension Crew {
    /// `name`'s phone with the server, after a load and everything that follows one.
    @discardableResult
    func visit(_ name: String, _ server: FakePagesServer) async -> GroupsModel {
        let model = phone(name)
        model.groupPages = FakePages(server: server, me: name)
        model.copyDelay = .zero
        for _ in 0..<2 {
            await model.load()
            await model.docLevelsTask?.value
            await model.settleRoles()
            await model.moveGroups()
            await model.poolTopUpTask?.value
            await model.docLevelsTask?.value
        }
        await model.settlePages()
        return model
    }

    /// The owner turns articles on and lets dana publish.
    func startPublishing(_ server: FakePagesServer) async throws -> UUID {
        let owner = await visit("mckay", server)
        #expect(await owner.turnOnArticles(in: try group("mckay")))
        #expect(await owner.setMayPublish(try member("dana", on: "mckay"), true, in: try group("mckay")))
        return try #require(try group("mckay").articlesPage)
    }
}

@Suite("Which page is a group's")
struct GroupArticlesReplayTests {
    private let page = GroupPageRef(page: UUID()), other = GroupPageRef(page: UUID())
    private let room = "!crew:totality"

    private func group(_ posts: [(String, GroupPost)]) throws -> Group {
        var events: [SharedRoomEvent] = [.roles(["mckay": 100, "dana": 75, "sam": 50])]
        for (index, (sender, post)) in ([("mckay", GroupPost(kind: .group, name: "Trail Crew", template: .empty))] + posts).enumerated() {
            events.append(.post(id: "$\(index)", sender: sender, date: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)),
                                body: try post.encoded()))
        }
        return try #require(Group.reading(SharedRoomHistory(events: events, members: [
            SharedRoomMember(username: "mckay", level: 100, isInvited: false),
            SharedRoomMember(username: "dana", level: 75, isInvited: false),
            SharedRoomMember(username: "sam", level: 50, isInvited: false),
        ], isEncrypted: true), room: room))
    }

    @Test func theOwnerSaysWhichAndCanSayNone() throws {
        #expect(try group([]).articles == nil)
        #expect(try group([("mckay", .articles(page))]).articles == page)
        #expect(try group([("mckay", .articles(page)), ("mckay", .articles(nil))]).articles == nil)
    }

    @Test func nobodyElseCan() throws {
        #expect(try group([("dana", .articles(other)), ("sam", .articles(other))]).articles == nil)
        #expect(try group([("mckay", .articles(page)), ("dana", .articles(other)), ("sam", .articles(nil))]).articles == page)
    }

    @Test func aSnapshotCarriesItAndAnAdminsNeverReplacesTheOwners() throws {
        var known = try group([("mckay", .articles(page))])
        #expect(GroupPost.snapshot(of: known).articles == page)
        #expect(try group([("mckay", .snapshot(of: known))]).articles == page)
        known.articles = other
        #expect(try group([("mckay", .articles(page)), ("dana", .snapshot(of: known))]).articles == page)
        #expect(try group([("mckay", .articles(nil)), ("dana", .snapshot(of: known))]).articles == nil)
        // Not even when the owner has said nothing.
        #expect(try group([("dana", .snapshot(of: known))]).articles == nil)
        // One from before groups could publish leaves it out, which doesn't mean there is none.
        known.articles = nil
        #expect(try group([("mckay", .articles(page)), ("mckay", .snapshot(of: known))]).articles == page)
    }

    @Test func whoHasHeardAddsUpForOnePageAndStartsAgainForAnother() throws {
        let first = ("mckay", GroupPost.articles(page, heard: ["dana"])), second = ("mckay", GroupPost.articles(page, heard: ["sam"]))
        #expect(try group([first, second]).articlesHeard == ["dana", "sam"])
        #expect(try group([first, ("dana", .articles(page, heard: ["sam"]))]).articlesHeard == ["dana"], "only the owner says")
        #expect(try group([first, ("mckay", .articles(other, heard: ["sam"]))]).articlesHeard == ["sam"])
        #expect(try group([first, ("mckay", .articles(nil))]).articlesHeard.isEmpty)
    }

    @Test func thePostSurvivesTheTripAndHoldsNoRoom() throws {
        let body = try GroupPost.articles(page).encoded()
        #expect(GroupPost.decode(body)?.articles == page)
        #expect(GroupPost.decode(body)?.kind == .articles)
        #expect(!body.contains(room))
        #expect(GroupPost.decode(try GroupPost.articles(GroupPageRef(page: UUID(), key: Data([1]))).encoded()) == nil)
    }
}

@MainActor
@Suite("A group's articles")
struct GroupArticlesTests {
    // MARK: Turning it on and off

    @Test func turningItOnMakesAPageNobodyElseCanPublishTo() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let owner = await crew.visit("mckay", server)
        await owner.loadArticles(in: try crew.group("mckay"))
        #expect(owner.articlePages[crew.room]?.phase == .off)
        #expect(owner.articlesValue(for: try crew.group("mckay")) == "Off")
        #expect(await owner.turnOnArticles(in: try crew.group("mckay")))
        let page = try #require(try crew.group("mckay").articlesPage)
        #expect(await server.pages[page]?.name == "Trail Crew")
        #expect(await server.pages[page]?.publishers.isEmpty == true)
        #expect(owner.articlePages[crew.room]?.phase == .on)
        #expect(owner.articlesValue(for: try crew.group("mckay")) == "On")
        let dana = await crew.visit("dana", server)
        #expect(try crew.group("dana").articlesPage == page)
        #expect(try await dana.articleGroups().map(\.group) == [nil])
    }

    @Test func onlyTheOwnerChangesIt() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        _ = try await crew.startPublishing(server)
        await server.forget()
        let dana = await crew.visit("dana", server)
        let group = try crew.group("dana")
        #expect(await dana.turnOffArticles(in: group) == false)
        #expect(await dana.turnOnArticles(in: group) == false)
        #expect(await dana.setMayPublish(try crew.member("sam", on: "dana"), true, in: group) == false)
        #expect(dana.notice == "Only the owner can change this.")
        #expect(await server.changes.isEmpty)
    }

    @Test func aPageTheGroupCouldntBeToldAboutIsntLeftBehind() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let owner = await crew.visit("mckay", server)
        crew.rooms.failPostTo = [crew.room]
        #expect(await owner.turnOnArticles(in: try crew.group("mckay")) == false)
        crew.rooms.failPostTo = []
        #expect(owner.notice != nil)
        #expect(await server.pages.isEmpty)
        #expect(try crew.group("mckay").articlesPage == nil)
    }

    @Test func turningItOffTakesEverythingDownAndOnAgainStartsEmpty() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "dana")
        let owner = await crew.visit("mckay", server)
        #expect(await owner.turnOffArticles(in: try crew.group("mckay")))
        #expect(await server.pages.isEmpty)
        #expect(try crew.group("mckay").articlesPage == nil)
        #expect(await owner.turnOnArticles(in: try crew.group("mckay")))
        #expect(try crew.group("mckay").articlesPage != page)
        #expect(owner.articlePages[crew.room]?.published.isEmpty == true)
    }

    @Test func offlineChangesNothingAndSaysWhy() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        await server.go(offline: true)
        let owner = crew.phone("mckay")
        #expect(await owner.turnOffArticles(in: try crew.group("mckay")) == false)
        #expect(owner.notice == GroupPageError.offline.localizedDescription)
        #expect(try crew.group("mckay").articlesPage == page)
        await #expect(throws: GroupPageError.offline) { _ = try await owner.articleGroups() }
    }

    // MARK: Who may publish

    @Test func thePublishAsListSaysWhereYouCanAndWhyNot() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let owner = await crew.visit("mckay", server)
        #expect(try await owner.articleGroups().map(\.detail) == ["Articles are off. Turn them on in the group’s settings."])
        let dana = await crew.visit("dana", server)
        dana.shownFirstName = { $0 == "mckay" ? "McKay" : nil }
        #expect(try await dana.articleGroups().map(\.detail) == ["Articles are off. McKay can turn them on."])

        let page = try await crew.startPublishing(server)
        await crew.visit("dana", server)
        #expect(try await dana.articleGroups() == [
            ArticleGroupChoice(id: crew.room, name: "Trail Crew", detail: "Admin", group: ArticleGroup(page: page, name: "Trail Crew")),
        ])
        #expect(await crew.visit("mckay", server).setMayPublish(try crew.member("dana", on: "mckay"), false, in: try crew.group("mckay")))
        await crew.visit("dana", server)
        #expect(try await dana.articleGroups().map(\.detail) == ["McKay chooses who can publish."])
        // Members aren't offered it at all.
        #expect(try await crew.visit("sam", server).articleGroups().isEmpty)
    }

    @Test func onlyAnAdminCanBeLetIn() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        let owner = await crew.visit("mckay", server)
        #expect(await owner.setMayPublish(try crew.member("sam", on: "mckay"), true, in: try crew.group("mckay")) == false)
        #expect(await server.pages[page]?.publishers == ["dana"])
    }

    @Test func someoneWhoStopsBeingAnAdminComesOffTheListAndTheirArticlesStay() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "dana")
        let owner = await crew.visit("mckay", server)
        #expect(await owner.setRole(.member, for: try crew.member("dana", on: "mckay"), in: try crew.group("mckay")))
        await crew.visit("mckay", server)
        #expect(await server.pages[page]?.publishers.isEmpty == true)
        #expect(await server.pages[page]?.articles.count == 1)
        await #expect(throws: ArticleRefusal.notAPublisher) { try await server.publish("Another", as: page, by: "dana") }
    }

    @Test func aRenamedGroupRenamesItsPageAndAQuietOneAsksNothing() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        let owner = await crew.visit("mckay", server)
        await server.forget()
        await owner.settlePages()
        #expect(await server.changes.isEmpty)
        #expect(await owner.update(try crew.group("mckay"), name: "Uinta Crew", showStatus: false))
        await crew.visit("mckay", server)
        #expect(await server.pages[page]?.name == "Uinta Crew")
        #expect(await server.changes == ["rename"])
    }

    @Test func anAdminOnTheListTakesArticlesDownAndOneWhoIsntCant() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "mckay")
        let dana = await crew.visit("dana", server)
        await dana.loadArticles(in: try crew.group("dana"))
        let state = try #require(dana.articlePages[crew.room])
        #expect(state.mayTakeDown && state.publishers.isEmpty)
        let article = try #require(state.published.first)
        #expect(await crew.visit("mckay", server).setMayPublish(try crew.member("dana", on: "mckay"), false, in: try crew.group("mckay")))
        crew.phone("dana")
        #expect(await dana.takeDown(article, in: try crew.group("dana")) == false)
        #expect(await server.pages[page]?.articles.count == 1)
        #expect(await crew.visit("mckay", server).setMayPublish(try crew.member("dana", on: "mckay"), true, in: try crew.group("mckay")))
        crew.phone("dana")
        #expect(await dana.takeDown(article, in: try crew.group("dana")))
        #expect(dana.articlePages[crew.room]?.published.isEmpty == true)
    }

    @Test func turningItOffSaysWhatItDoes() {
        #expect(GroupArticlesView.consequence(of: 2)
            == "2 published articles are taken down for everyone. Copies readers saved stay. The drafts stay with whoever wrote them.")
        #expect(GroupArticlesView.consequence(of: 1).hasPrefix("1 published article is taken down"))
    }

    // MARK: Handing the group over

    /// Offers the group from `owner` to `heir` and has it accepted. Nothing has moved yet.
    private func startHandover(_ crew: Crew, from owner: String, to heir: String, _ server: FakePagesServer) async throws {
        crew.rooms.hidesRedacted = true
        crew.rooms.hidesEarlierPosts = true
        #expect(await crew.visit(owner, server).handOver(try crew.group(owner), to: try crew.member(heir, on: owner)))
        #expect(await crew.visit(heir, server).answerHandover(true, in: try crew.group(heir)))
    }

    @Test func handingTheGroupOverMovesThePage() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        let first = try #require(await server.pages[page]).binding
        try await server.publish("Three days in the Uintas", as: page, by: "dana")
        try await startHandover(crew, from: "mckay", to: "dana", server)
        for name in ["mckay", "dana", "mckay", "dana", "sam", "leo", "dana", "mckay", "dana"] {
            let isFinished = crew.phones["mckay"]?.follows.isEmpty == false
            if !isFinished { #expect(await server.pages[page]?.next == nil, "nothing to accept while it can be called off") }
            await crew.visit(name, server)
            let now = await server.pages[page]
            #expect(now?.owner == "mckay" || now?.owner == "dana", "somebody always owns it")
        }
        let new = try #require(crew.phones["dana"]?.group(crew.room))
        #expect(new.owner == "dana" && new.articlesPage == page)
        let now = try #require(await server.pages[page])
        #expect(now.owner == "dana" && now.next == nil)
        #expect(now.binding != first && now.binding == new.articles?.binding(to: new.room), "it's the new room's now")
        // The old owner is an admin of the new group, so they can still publish until the new owner says otherwise.
        #expect(now.publishers == ["mckay"])
        #expect(now.articles.count == 1)
        #expect(await server.changes.count(where: { $0 == "accept" }) == 1)
        #expect(await server.changes.count(where: { $0 == "offer dana" }) == 1)
        #expect(crew.phones["mckay"]?.follows[new.room]?.chores.contains(.articles) == false)
    }

    @Test func untilTheOldOwnersPhoneOffersItTheNewOwnerSeesItIsWaiting() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await startHandover(crew, from: "mckay", to: "dana", server)
        await crew.visit("mckay", server)
        for _ in 0..<3 { await crew.visit("dana", server) }
        let dana = crew.phone("dana"), new = try #require(dana.group(crew.room))
        try #require(new.owner == "dana")
        #expect(await server.pages[page]?.owner == "mckay")
        await dana.loadArticles(in: new)
        #expect(dana.articlePages[new.room]?.phase == .on && dana.articlePages[new.room]?.waitsFor == "mckay")
        // No second page while the first is on its way.
        #expect(await dana.turnOnArticles(in: new) == false)
        #expect(await server.pages.count == 1)
        await crew.visit("mckay", server)
        await crew.visit("dana", server)
        #expect(await server.pages[page]?.owner == "dana")
        #expect(dana.articlePages[new.room]?.waitsFor == nil)
    }

    /// The new owner's phone after the move, before the page is offered, with nothing kept about the handover and no
    /// way into the old rooms.
    private func newOwnerWithNoHistory(_ crew: Crew, _ server: FakePagesServer) async throws -> (GroupsModel, Group) {
        try await startHandover(crew, from: "mckay", to: "dana", server)
        await crew.visit("mckay", server)
        for _ in 0..<3 { await crew.visit("dana", server) }
        let dana = crew.phone("dana"), new = try #require(dana.group(crew.room))
        try #require(new.owner == "dana" && new.room != crew.room)
        crew.rooms.rooms[crew.room]?.joined.remove("dana")
        dana.follows = [:]
        return (dana, new)
    }

    @Test func aNewPhoneNeverMakesASecondPageOrDeletesOnAGuess() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "mckay")
        let (dana, new) = try await newOwnerWithNoHistory(crew, server)
        await server.forget()
        for hides in [true, false] {
            crew.rooms.hidesPredecessor = hides
            #expect(await dana.turnOnArticles(in: new) == false)
            #expect(await dana.turnOffArticles(in: new) == false)
            #expect(dana.group(new.room)?.articlesPage == page)
        }
        await dana.loadArticles(in: new)
        #expect(dana.articlePages[new.room]?.waitsFor != nil)
        crew.rooms.hidesPredecessor = true
        #expect(await dana.deleteGroup(new) == false)
        #expect(dana.notice?.contains("can’t tell yet") == true)
        #expect(try await dana.articleGroups().first { $0.id == new.room }?.group == nil)
        #expect(await server.changes.isEmpty)
        #expect(await server.pages.count == 1)
        #expect(await server.pages[page]?.articles.count == 1)
        // The room says which one it follows, so what's up there is this group's, and Dana is on its list.
        crew.rooms.hidesPredecessor = false
        #expect(await dana.deleteGroup(new))
        #expect(await server.pages[page]?.articles.isEmpty == true)
    }

    /// The page can't become theirs, but someone on its list can still take everything down and delete the group.
    @Test func aNewOwnerWithTooManyPagesCanStillDeleteTheGroup() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "mckay")
        try await startHandover(crew, from: "mckay", to: "dana", server)
        await server.fill(for: "dana")
        await crew.visit("mckay", server)
        for _ in 0..<3 { await crew.visit("dana", server) }
        await crew.visit("mckay", server)
        try #require(await server.pages[page]?.next == "dana")
        let dana = await crew.visit("dana", server)
        try #require(await server.pages[page]?.owner == "mckay")
        #expect(await dana.deleteGroup(try #require(dana.group(crew.room))))
        #expect(await server.pages[page]?.articles.isEmpty == true)
    }

    @Test func anOfferThatChangedSinceThePhoneLookedIsntTaken() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await startHandover(crew, from: "mckay", to: "dana", server)
        await crew.visit("mckay", server)
        for _ in 0..<3 { await crew.visit("dana", server) }
        await crew.visit("mckay", server)
        try #require(await server.pages[page]?.next == "dana")
        let real = await server.pages[page]?.nextBinding
        let dana = crew.phone("dana")
        dana.settledPages = [:]
        await server.afterNextStatus { $0.nextBinding = String(repeating: "0", count: 64) }
        await dana.settlePages()
        #expect(await server.pages[page]?.owner == "mckay")
        try await FakePages(server: server, me: "mckay").offer(page, to: "dana", binding: try #require(real))
        await crew.visit("dana", server)
        #expect(await server.pages[page]?.owner == "dana")
    }

    @Test func aCancelledHandoverNeverGivesThePageAway() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await startHandover(crew, from: "mckay", to: "dana", server)
        let owner = await crew.visit("mckay", server)
        let heir = FakePages(server: server, me: "dana")
        // While it moves, whatever Dana's phone sends.
        await #expect(throws: GroupPageError.notAllowed) { try await heir.accept(page, binding: "") }
        #expect(await owner.turnOffArticles(in: try crew.group("mckay")) == false)
        #expect(await owner.cancelHandover(in: try crew.group("mckay")))
        for name in ["dana", "mckay", "dana", "mckay"] { await crew.visit(name, server) }
        await #expect(throws: GroupPageError.notAllowed) { try await heir.accept(page, binding: "") }
        let now = try #require(await server.pages[page])
        #expect(now.owner == "mckay" && now.next == nil && now.publishers == ["dana"])
        #expect(await !server.changes.contains { $0.hasPrefix("offer") })
    }

    // MARK: Another group's page

    @Test func aGroupThatNamesAnothersPageGetsNothing() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        let real = try #require(try crew.group("mckay").articles)
        // Dana makes a group of their own, asks McKay in as an admin and says McKay's page is this group's. Dana is in
        // Trail Crew, so they even have its key.
        let dana = await crew.visit("dana", server)
        let theirs = try #require(await dana.create(name: "Trail Crew Official", template: .empty, showStatus: false))
        #expect(await dana.invite("mckay", as: .admin, to: try #require(dana.group(theirs))))
        for ref in [real, GroupPageRef(page: page)] {
            crew.rooms.post(try GroupPost.articles(ref).encoded(), to: theirs, as: "dana")
            await server.forget()
            let owner = await crew.visit("mckay", server)
            if let invite = owner.invites.first(where: { $0.room == theirs }) { await owner.accept(invite) }
            for name in ["mckay", "dana", "mckay", "dana"] { await crew.visit(name, server) }
            #expect(owner.group(theirs)?.articlesPage == page, "it's named there")
            #expect(await server.changes.isEmpty)
            let now = try #require(await server.pages[page])
            #expect(now.owner == "mckay" && now.next == nil && now.name == "Trail Crew" && now.publishers == ["dana"])
            // Nor is it offered as that group's, to anyone.
            crew.phone("mckay")
            #expect(try await owner.articleGroups().first { $0.id == theirs }?.group == nil)
            #expect(try await owner.articleGroups().first { $0.id == crew.room }?.group?.page == page)
            crew.phone("dana")
            #expect(try await dana.articleGroups().first { $0.id == theirs }?.group == nil)
            await dana.loadArticles(in: try #require(dana.group(theirs)))
            #expect(dana.articlePages[theirs]?.phase == .off)
        }
        // Turning Articles on there makes a page of its own.
        #expect(await dana.turnOnArticles(in: try #require(dana.group(theirs))))
        #expect(await server.pages.count == 2)
        #expect(dana.group(theirs)?.articlesPage != page)
    }

    // MARK: People who join later

    @Test func someoneWithAnOldStyleInvitationIsToldOnceTheOwnersPhoneOpens() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        crew.rooms.hidesEarlierPosts = true
        let page = try await crew.startPublishing(server)
        await crew.visit("mckay", server)
        func said() -> Int { crew.kinds().filter { $0 == .articles }.count }
        #expect(said() == 1, "everyone here heard when it was turned on")
        // Priya's invitation comes from an app that knows nothing of articles: its snapshot has no page in it.
        let owner = crew.phone("mckay")
        var old = try crew.group("mckay")
        old.articles = nil
        try await crew.rooms.inviteOnly("priya", to: crew.room)
        crew.rooms.rooms[crew.room]?.levels["priya"] = GroupRole.member.rawValue
        try crew.say(.snapshot(of: old), as: "mckay")
        await crew.visit("mckay", server)
        #expect(said() == 1, "nobody new until Priya has joined")
        let priya = await crew.visit("priya", server)
        await priya.accept(try #require(priya.invites.first))
        await crew.visit("priya", server)
        #expect(try crew.group("priya").articles == nil)

        await server.forget()
        await crew.visit("mckay", server)
        #expect(said() == 2)
        await crew.visit("priya", server)
        #expect(try crew.group("priya").articlesPage == page)
        await priya.loadArticles(in: try crew.group("priya"))
        #expect(priya.articlePages[crew.room]?.phase == .on)
        // The same page, and it isn't said again, on this phone or after it forgets what it posted.
        #expect(await server.changes.isEmpty)
        await crew.visit("mckay", server)
        owner.settledPages = [:]
        owner.toldOfPage = [:]
        await crew.visit("mckay", server)
        // Somebody leaving isn't news either.
        crew.rooms.rooms[crew.room]?.joined.remove("leo")
        await crew.visit("mckay", server)
        #expect(said() == 2)
    }

    @Test func anAnnouncementThatDidntGoOutIsTriedAgain() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        crew.rooms.hidesEarlierPosts = true
        let page = try await crew.startPublishing(server)
        // An admin's invitation doesn't count for the page, whatever it says.
        #expect(await crew.visit("dana", server).invite("priya", as: .member, to: try crew.group("dana")))
        let priya = await crew.visit("priya", server)
        await priya.accept(try #require(priya.invites.first))
        crew.rooms.failPostTo = [crew.room]
        await crew.visit("mckay", server)
        crew.rooms.failPostTo = []
        await crew.visit("priya", server)
        #expect(try crew.group("priya").articles == nil)
        await crew.visit("mckay", server)
        await crew.visit("priya", server)
        #expect(try crew.group("priya").articlesPage == page)
    }

    // MARK: Deleting the group

    @Test func deletingTheGroupTakesItsArticlesDownFirst() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "dana")
        let owner = await crew.visit("mckay", server)
        await server.go(offline: true)
        #expect(await owner.deleteGroup(try crew.group("mckay")) == false)
        #expect(owner.notice?.contains("articles couldn’t be taken down") == true)
        #expect(crew.isIn("dana", crew.room))
        await server.go(offline: false)
        // Nor when this build has no server to ask.
        owner.groupPages = nil
        #expect(await owner.deleteGroup(try crew.group("mckay")) == false)
        #expect(owner.notice?.contains("articles") == true)
        #expect(crew.isIn("dana", crew.room))
        #expect(await server.pages[page]?.articles.count == 1)
        owner.groupPages = FakePages(server: server, me: "mckay")
        #expect(await owner.deleteGroup(try crew.group("mckay")))
        #expect(await server.pages.isEmpty)
    }

    @Test func aNewOwnerCantDeleteTheGroupAndLeaveItsArticlesUp() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "mckay")
        try await startHandover(crew, from: "mckay", to: "dana", server)
        await crew.visit("mckay", server)
        for _ in 0..<3 { await crew.visit("dana", server) }
        let dana = crew.phone("dana"), new = try #require(dana.group(crew.room))
        try #require(new.owner == "dana")
        // The page is still McKay's, and McKay took Dana off its list meanwhile.
        try await FakePages(server: server, me: "mckay").setPublisher("dana", false, on: page)
        #expect(await dana.deleteGroup(new) == false)
        #expect(dana.notice?.contains("still with its owner before you") == true)
        #expect(await server.pages[page]?.articles.count == 1)
        #expect(dana.group(crew.room) != nil)
        try await FakePages(server: server, me: "mckay").setPublisher("dana", true, on: page)
        // Taken off again just after Dana's phone asked, when a list of what's up would leave out what they can't see.
        await server.afterNextStatus { $0.publishers = [] }
        #expect(await dana.deleteGroup(try #require(dana.group(crew.room))) == false)
        #expect(await server.pages[page]?.articles.count == 1)
        try await FakePages(server: server, me: "mckay").setPublisher("dana", true, on: page)
        #expect(await dana.deleteGroup(try #require(dana.group(crew.room))))
        #expect(await server.pages[page]?.articles.isEmpty == true)
    }

    @Test func deletingAGroupThatNamesAnothersPageLeavesThatPageAlone() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "mckay")
        let ref = try #require(try crew.group("mckay").articles)
        // Dana may take this page's articles down, and says it's their own group's too.
        let dana = await crew.visit("dana", server)
        let theirs = try #require(await dana.create(name: "Wasatch Skiers", template: .empty, showStatus: false))
        crew.rooms.post(try GroupPost.articles(ref).encoded(), to: theirs, as: "dana")
        await crew.visit("dana", server)
        #expect(await dana.deleteGroup(try #require(dana.group(theirs))))
        #expect(await server.pages[page]?.articles.count == 1)
    }
}
