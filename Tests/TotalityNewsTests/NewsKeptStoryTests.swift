import Foundation
import Testing
import TotalityCore
@testable import TotalityNews

private struct FakeReader: ArticleReading {
    let text: String?
    func articleText(at url: URL) async -> String? { text }
}

private struct NoNetwork: NewsFetching {
    func feed(_ source: NewsSource) async throws -> [NewsArticle] { [] }
    func discover(_ topic: String) async throws -> [NewsArticle] { [] }
    func publishers(matching query: String) async throws -> [NewsSource] { [] }
}

private func temporaryStore() -> FileBlobStore {
    try! FileBlobStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("news-" + UUID().uuidString))
}

@Suite("Saved stories keep their text")
@MainActor
struct NewsKeptStoryTests {
    private let story = NewsArticle(title: "Snow", summary: "Short.", source: "Post",
                                    url: URL(string: "https://example.com/snow")!, date: nil)

    private func model(_ store: FileBlobStore, key: ContentRootKey, reads text: String?) -> NewsModel {
        let model = NewsModel(library: NewsLibrary(store: store, rootKey: key), network: NoNetwork())
        model.articleReader = FakeReader(text: text)
        return model
    }

    @Test func theArticleIsKeptSealedAndRemoveHasUndo() async throws {
        let store = temporaryStore(), key = try ContentRootKey.generate()
        let first = model(store, key: key, reads: "The whole article.")
        await first.load()
        await first.toggleSaved(story)
        let again = model(store, key: key, reads: nil)
        await again.load()
        #expect(again.kept(story).text == "The whole article.")
        #expect(NewsModel.listenStory(for: again.kept(story), reference: again.reference(story))?
            .spokenText.hasSuffix("The whole article.") == true)
        await again.toggleSaved(story)
        #expect(!again.isSaved(story))
        await again.undoRemove()
        #expect(again.kept(story).text == "The whole article.")
    }

    @Test func noArticleLeavesTheLink() async throws {
        let model = model(temporaryStore(), key: try .generate(), reads: nil)
        await model.load()
        await model.toggleSaved(story)
        #expect(model.isSaved(story))
        #expect(model.kept(story).linkOnly == true)
        #expect(model.kept(story).text == nil)
    }

    @Test func theFeedsOwnArticleWinsOverThePage() async throws {
        var full = story
        full.feedText = "From the feed."
        let model = model(temporaryStore(), key: try .generate(), reads: "From the page.")
        await model.load()
        await model.toggleSaved(full)
        #expect(model.kept(story).text == "From the feed.")
        #expect(model.kept(story).feedText == nil)
    }

    @Test func aTeaserIsNotTheArticle() {
        #expect(NewsXML.fullText("<p>Read more.</p>") == nil)
        let long = String(repeating: "word ", count: 150)
        #expect(NewsXML.fullText("<p>\(long)</p><p>\(long)</p>")?.contains("\n\n") == true)
    }

    @Test func aRecordWithoutTextStillOpens() throws {
        let old = #"{"title":"t","summary":"s","source":"p","url":"https://example.com/a"}"#
        let article = try JSONDecoder().decode(NewsArticle.self, from: Data(old.utf8))
        #expect(article.text == nil && article.linkOnly == nil)
    }

    @Test func samplesAreNotInAReleaseBuild() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/TotalityNews/NewsDebugSample.swift")
        let source = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(source.hasPrefix("#if DEBUG"))
        #expect(source.hasSuffix("#endif"))
        #expect(!source.contains("#else"))
    }
}
