import Foundation
import Testing
@testable import TotalityCore

@Suite("Articles from a group")
struct GroupPagesTests {
    private let group = ArticleGroup(page: UUID(), name: "Trail Crew")

    private func submission(_ audience: ArticleAudience, group: ArticleGroup?) -> ArticleSubmission {
        var draft = ArticleDraft()
        draft.group = group
        return ArticleSubmission(title: "Three days in the Uintas", markdown: "Four of us left at first light.", draft: draft, audience: audience)
    }

    @Test func aGroupsArticleIsAlwaysPublic() {
        #expect(submission(.everyone, group: group).problem == nil)
        #expect(submission(.friends, group: group).problem != nil)
        #expect(submission(.closeFriends, group: group).problem != nil)
        #expect(submission(.friends, group: nil).problem == nil)
    }

    @Test func draftsFromBeforeGroupsStillOpen() throws {
        let old = Data(#"{"subtitle":"What we packed","tags":"hiking","audience":"friends"}"#.utf8)
        let draft = try JSONDecoder().decode(ArticleDraft.self, from: old)
        #expect(draft.group == nil && draft.audience == .friends)
        var new = draft
        new.group = group
        #expect(try JSONDecoder().decode(ArticleDraft.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func namesFitTheServersRules() {
        #expect(GroupPageName.clean("  Trail   Crew ") == "Trail Crew")
        #expect(GroupPageName.clean("Trail\nCrew") == "Trail Crew")
        #expect(GroupPageName.clean("Trail\u{202E}Crew") == "TrailCrew")
        #expect(GroupPageName.clean(" \n ") == "Group")
        #expect(GroupPageName.clean(String(repeating: "a", count: 200)).unicodeScalars.count == 80)
        for name in ["  Trail   Crew ", "Trail\u{202E}Crew", String(repeating: "a b", count: 60)] {
            #expect(GroupPageName.clean(GroupPageName.clean(name)) == GroupPageName.clean(name), "a clean name never asks for another rename")
        }
    }

    @Test func aPageFitsOnlyTheRoomItWasMadeFor() {
        let ref = GroupPageRef(page: UUID())
        #expect(ref.isValid && ref.binding(to: "!crew:totality") == ref.binding(to: "!crew:totality"))
        #expect(ref.binding(to: "!crew:totality") != ref.binding(to: "!other:totality"))
        #expect(GroupPageRef(page: ref.page).binding(to: "!crew:totality") != ref.binding(to: "!crew:totality"), "a guessed key doesn't fit")
        #expect(ref.binding(to: "!crew:totality").wholeMatch(of: /[0-9a-f]{64}/) != nil)
        #expect(!GroupPageRef(page: UUID(), key: Data()).isValid)
    }

    @Test func linksNameTheWriterNotTheGroup() throws {
        let id = UUID()
        #expect(ArticleLink.url(handle: "mckayclemens", title: "Three days in the Uintas", id: id)?.absoluteString
            == "https://app.usetotality.com/@mckayclemens/three-days-in-the-uintas-\(id.uuidString.lowercased())")
        #expect(ArticleLink.url(handle: "not a handle", title: "Uintas", id: id) == nil)
    }

    @Test func anArticleThisPersonCantReadIsOnlyAnID() throws {
        let (seen, hidden) = (UUID(), UUID())
        let list = try RestGroupPages.articles(from: Data("""
        [{"id":"\(seen)","title":"Three days in the Uintas","handle":"dana","published_at":"2026-12-24T18:00:00.123456+00:00"},
         {"id":"\(hidden)","title":null,"handle":null,"published_at":null}]
        """.utf8))
        #expect(list.map(\.id) == [seen, hidden])
        #expect(list[0].details?.title == "Three days in the Uintas" && list[0].url != nil)
        #expect(list[1].details == nil && list[1].url == nil)
    }

    @Test func theServersRefusalsBecomePlainWords() {
        func error(_ status: Int, _ json: String) -> GroupPageError { RestGroupPages.error(status: status, data: Data(json.utf8)) }
        #expect(error(401, "{}") == .signedOut)
        #expect(error(404, #"{"code":"PGRST202","message":"Could not find the function"}"#) == .unavailable)
        #expect(error(400, #"{"code":"42703","message":"column does not exist"}"#) == .unavailable)
        #expect(error(400, #"{"code":"P0002","message":"group page: no such person"}"#) == .noSuchPerson)
        #expect(error(400, #"{"code":"23514","message":"group page: too many"}"#) == .tooMany)
        #expect(error(403, #"{"code":"42501","message":"group page: not the owner"}"#) == .notAllowed)
        #expect(error(500, "<html>") == .failed)
    }
}
