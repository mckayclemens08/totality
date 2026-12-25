import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Totality's server for groups' pages, with the rules of `20261224000001_group_articles.sql` that a phone meets.
actor FakePagesServer {
    struct Page {
        var name: String
        var owner: String
        var publishers: Set<String> = []
        var next: String?
        var articles: [GroupPageArticle] = []
    }

    var pages: [UUID: Page] = [:]
    var offline = false
    /// Everything asked for that changes something, in order.
    var changes: [String] = []

    func go(offline: Bool) { self.offline = offline }
    func forget() { changes = [] }

    func own(_ page: UUID, _ me: String) throws -> Page {
        if offline { throw GroupPageError.offline }
        guard let found = pages[page], found.owner == me else { throw GroupPageError.notAllowed }
        return found
    }

    func create(_ name: String, _ me: String) throws -> UUID {
        if offline { throw GroupPageError.offline }
        let id = UUID()
        pages[id] = Page(name: name, owner: me)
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
                                      nextOwner: page.owner == me ? page.next : nil, isOfferedToMe: page.next == me)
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

    func accept(_ page: UUID, _ me: String) throws {
        if offline { throw GroupPageError.offline }
        guard var found = pages[page], found.owner == me || found.next == me else { throw GroupPageError.notAllowed }
        guard found.owner != me else { return }
        found.publishers.insert(found.owner)
        found.publishers.remove(me)
        (found.owner, found.next) = (me, nil)
        pages[page] = found
        changes.append("accept")
    }
}

/// The server as one account sees it.
struct FakePages: GroupPageService {
    let server: FakePagesServer
    let me: String

    func create(name: String) async throws -> UUID { try await server.create(name, me) }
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
    func offer(_ page: UUID, to handle: String?) async throws {
        try await server.change(page, me, "offer \(handle ?? "nobody")") { $0.next = handle }
    }
    func accept(_ page: UUID) async throws { try await server.accept(page, me) }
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
    private let page = UUID(), other = UUID()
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
        #expect(try group([]).articlesPage == nil)
        #expect(try group([("mckay", .articles(page))]).articlesPage == page)
        #expect(try group([("mckay", .articles(page)), ("mckay", .articles(nil))]).articlesPage == nil)
    }

    @Test func nobodyElseCan() throws {
        #expect(try group([("dana", .articles(other)), ("sam", .articles(other))]).articlesPage == nil)
        #expect(try group([("mckay", .articles(page)), ("dana", .articles(other)), ("sam", .articles(nil))]).articlesPage == page)
    }

    @Test func aSnapshotCarriesItAndAnAdminsNeverReplacesTheOwners() throws {
        var known = try group([("mckay", .articles(page))])
        #expect(GroupPost.snapshot(of: known).articlesPage == page)
        #expect(try group([("mckay", .snapshot(of: known))]).articlesPage == page)
        known.articlesPage = other
        #expect(try group([("mckay", .articles(page)), ("dana", .snapshot(of: known))]).articlesPage == page)
        #expect(try group([("mckay", .articles(nil)), ("dana", .snapshot(of: known))]).articlesPage == nil)
    }

    @Test func thePostSurvivesTheTripAndHoldsNoRoom() throws {
        let body = try GroupPost.articles(page).encoded()
        #expect(GroupPost.decode(body)?.articlesPage == page)
        #expect(GroupPost.decode(body)?.kind == .articles)
        #expect(!body.contains(room))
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

    @Test func handingTheGroupOverMovesThePage() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        try await server.publish("Three days in the Uintas", as: page, by: "dana")
        crew.rooms.hidesRedacted = true
        crew.rooms.hidesEarlierPosts = true
        #expect(await crew.visit("mckay", server).handOver(try crew.group("mckay"), to: try crew.member("dana", on: "mckay")))
        #expect(await server.pages[page]?.next == nil)
        #expect(await crew.visit("dana", server).answerHandover(true, in: try crew.group("dana")))
        for name in ["mckay", "dana", "mckay", "dana", "sam", "leo", "dana", "mckay", "dana"] {
            await crew.visit(name, server)
            let now = await server.pages[page]
            #expect(now?.owner == "mckay" || now?.owner == "dana", "somebody always owns it")
        }
        let new = try #require(crew.phones["dana"]?.group(crew.room))
        #expect(new.owner == "dana" && new.articlesPage == page)
        let now = try #require(await server.pages[page])
        #expect(now.owner == "dana" && now.next == nil)
        // The old owner is an admin of the new group, so they can still publish until the new owner says otherwise.
        #expect(now.publishers == ["mckay"])
        #expect(now.articles.count == 1)
        #expect(await server.changes.count(where: { $0 == "accept" }) == 1)
    }

    @Test func aHandoverThatIsCalledOffKeepsThePage() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        let page = try await crew.startPublishing(server)
        #expect(await crew.visit("mckay", server).handOver(try crew.group("mckay"), to: try crew.member("dana", on: "mckay")))
        #expect(await crew.visit("dana", server).answerHandover(true, in: try crew.group("dana")))
        let owner = await crew.visit("mckay", server)
        #expect(await server.pages[page]?.next == "dana")
        #expect(await owner.turnOffArticles(in: try crew.group("mckay")) == false)
        #expect(await owner.cancelHandover(in: try crew.group("mckay")))
        await crew.visit("mckay", server)
        let now = try #require(await server.pages[page])
        #expect(now.owner == "mckay" && now.next == nil && now.publishers == ["dana"])
    }

    // MARK: Deleting the group

    @Test func deletingTheGroupTakesItsArticlesDownFirst() async throws {
        let crew = try await Crew(), server = FakePagesServer()
        _ = try await crew.startPublishing(server)
        let owner = await crew.visit("mckay", server)
        await server.go(offline: true)
        #expect(await owner.deleteGroup(try crew.group("mckay")) == false)
        #expect(owner.notice?.contains("articles couldn’t be taken down") == true)
        #expect(crew.isIn("dana", crew.room))
        await server.go(offline: false)
        #expect(await owner.deleteGroup(try crew.group("mckay")))
        #expect(await server.pages.isEmpty)
    }
}
