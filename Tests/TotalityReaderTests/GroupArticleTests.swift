import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
@Suite("An article from a group's doc")
struct GroupArticleTests {
    private let group = ArticleGroup(page: UUID(), name: "Trail Crew")

    private func reader() async throws -> ReaderModel {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        return model
    }

    @Test func aDocsCopyIsOneDraftOfYourOwnMadeOnlyWhenSaved() async throws {
        let reader = try await reader()
        let article = DocArticle(title: "Three days in the Uintas", body: "Four of us left at first light.", group: group)
        #expect(article.draft.group == group && article.draft.publicationID == nil)
        let copy = DocArticleCopy()
        #expect(reader.items.isEmpty, "looking at the article screen makes nothing")

        try await copy.save(article.draft, of: article, in: reader)
        var published = article.draft
        published.publicationID = UUID()
        published.audience = .everyone
        try await copy.save(published, of: article, in: reader)
        #expect(reader.items.count == 1)
        let item = try #require(reader.items.first)
        #expect(item.id == copy.item && item.title == "Three days in the Uintas")
        #expect(item.article == published)
    }

    @Test func aTitleEditedInPreviewIsTheDrafts() async throws {
        let reader = try await reader()
        let article = DocArticle(title: "Old name", body: "Words.", group: group)
        let copy = DocArticleCopy()
        await copy.retitle("New name", in: reader)
        try await copy.save(article.draft, of: article, in: reader)
        #expect(reader.items.map(\.title) == ["New name"])
        await copy.retitle("Newer name", in: reader)
        #expect(reader.items.map(\.title) == ["Newer name"])
    }

    @Test func whatIsAboutToHappenIsSaidInFull() {
        let words = ArticlePublishingView.consequence(as: "Trail Crew")
        #expect(words.contains("isn’t encrypted") && words.contains("your username") && words.contains("Trail Crew"))
    }
}
