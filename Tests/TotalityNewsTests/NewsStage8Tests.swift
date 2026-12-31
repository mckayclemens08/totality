import Foundation
import Testing
import TotalityCore
@testable import TotalityNews

private actor Network: NewsFetching {
    private(set) var asked: [String] = []
    private var stories = ["one"]
    private var failing = false
    private var publishersFail = false

    func answer(_ titles: [String]) { stories = titles }
    func fail() { failing = true }
    func failPublishers() { publishersFail = true }

    private func articles(_ source: String, feed: URL? = nil) throws -> [NewsArticle] {
        if failing { throw NewsError.badResponse }
        return stories.map {
            NewsArticle(title: $0, summary: "", source: source, url: URL(string: "https://example.com/" + $0)!,
                        date: nil, feedURL: feed)
        }
    }

    func feed(_ source: NewsSource) async throws -> [NewsArticle] {
        guard source == NewsSource.defaults[0] else { return [] }
        return try articles(source.name, feed: source.url)
    }

    func discover(_ topic: String) async throws -> [NewsArticle] {
        asked.append("stories:" + topic)
        return try articles("GDELT")
    }

    func publishers(matching query: String) async throws -> [NewsSource] {
        asked.append("publishers:" + query)
        if publishersFail { throw NewsError.badResponse }
        return []
    }
}

@MainActor
struct NewsStage8Tests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func model(_ network: Network, _ key: ContentRootKey) throws -> NewsModel {
        NewsModel(library: NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: key), network: network)
    }

    @Test func lastTopStoriesShowBeforeAnyRefreshAndSurviveEmptyAndFailedOnes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        let first = try model(Network(), key)
        await first.refreshTopStories()
        await first.close()

        let network = Network()
        let second = try model(network, key)
        await second.load()
        #expect(second.todayStories.map(\.title) == ["one"])
        #expect(await network.asked.isEmpty)
        await network.answer([])
        await second.refreshTopStories(force: true)
        #expect(second.todayStories.map(\.title) == ["one"])
        await network.fail()
        await second.refreshHeadlines()
        #expect(second.todayStories.map(\.title) == ["one"])
    }

    @Test func aFeedThatAnswersWithNothingKeepsItsLastHeadlines() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let network = Network()
        let news = try model(network, try .generate())
        await news.refresh()
        await network.answer([])
        await news.refresh()
        #expect(news.record.latest.map(\.title) == ["one"])
    }

    @Test func noSearchWordsLeaveUntilThePersonHasBeenToldOnce() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        let network = Network()
        let news = try model(network, key)
        await news.load()
        await news.suggestPublishers("avalanche")
        #expect(await !news.searchOutside("avalanche"))
        #expect(await network.asked.isEmpty)
        await news.acknowledgeSearch()
        #expect(await news.searchOutside("avalanche"))
        #expect(await network.asked.sorted() == ["publishers:avalanche", "stories:avalanche"])

        let later = try model(network, key)
        await later.load()
        #expect(later.toldSearch)
    }

    @Test func oneSearchServiceFailingSaysSoAndKeepsWhatTheOtherFound() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(NewsHomeView.searchDisclosure.contains("Wikidata") && NewsHomeView.searchDisclosure.contains("GDELT"))
        let network = Network()
        let news = try model(network, try .generate())
        await news.load()
        await news.acknowledgeSearch()
        await network.failPublishers()
        #expect(await news.searchOutside("avalanche"))
        #expect(news.publisherNotice != nil)
        #expect(news.discovered.map(\.title) == ["one"])
        await network.fail()
        await news.searchOutside("avalanche")
        #expect(news.discoveryNotice != nil)
        #expect(news.discovered.map(\.title) == ["one"])
    }

    @Test func aHiddenStoryStaysAwayUntilUndone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let news = try model(Network(), try .generate())
        await news.refreshTopStories()
        let story = try #require(news.todayStories.first)
        await news.hide(story)
        #expect(news.todayStories.isEmpty)
        #expect(news.justHidden == story)
        await news.undoHide()
        #expect(news.todayStories == [story])
    }

    @Test func theOpenStoryKeepsItsPublisherLinkAfterARefreshDropsIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let network = Network()
        let news = try model(network, try .generate())
        await news.refreshTopStories()
        let story = try #require(news.todayStories.first)
        news.read(story)
        await network.answer(["two"])
        await news.refreshTopStories(force: true)
        #expect(news.reading == story)
        #expect(await news.articleURL(for: news.reference(story)) == story.url)
        await news.close()
        #expect(news.reading == nil)
    }
}
