import Foundation
import Testing
import TotalityCore
@testable import TotalityNews

struct NewsTests {
    @Test func aNewsShareIncludesOnlyTheHeadlineAndPublisherURL() throws {
        let url = try #require(URL(string: "https://www.nasa.gov/mission/artemis-ii/"))
        let article = NewsArticle(title: "NASA’s Artemis II mission", summary: "Four astronauts will fly around the Moon.", source: "NASA", url: url, date: nil)
        let request = try #require(article.messageShare)
        #expect(request.messageText == "NASA’s Artemis II mission\n\(url.absoluteString)")
    }
    @Test func readsRSSAndAtom() throws {
        let source = NewsSource.defaults[0]
        let rss = #"<rss version="2.0"><channel><item><title>NASA’s Artemis II mission</title><description><![CDATA[<p>Four astronauts will fly around the Moon.</p>]]></description><link>https://www.nasa.gov/mission/artemis-ii/</link><pubDate>Fri, 27 Nov 2026 12:00:00 +0000</pubDate></item></channel></rss>"#
        let atom = #"<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>NASA’s Artemis II mission</title><link rel="alternate" href="/mission/artemis-ii/"/><updated>2026-11-27T12:00:00Z</updated></entry></feed>"#
        let first = try #require(NewsXML.read(Data(rss.utf8), source: source).first)
        let second = try #require(NewsXML.read(Data(atom.utf8), source: source).first)
        #expect(first.url == second.url)
        #expect(first.date == second.date)
        #expect(first.summary == "Four astronauts will fly around the Moon.")
        #expect(first.feedURL == source.url)
    }

    @Test func discoveryShowsPublisherMetadataAndNoArticleBody() throws {
        let json = #"{"articles":[{"title":"NASA’s Artemis II mission","url":"https://www.nasa.gov/mission/artemis-ii/","domain":"nasa.gov","seendate":"20261127T120000Z","body":"Publisher article"}]}"#
        let story = try #require(NewsNetwork.discoveryArticles(Data(json.utf8)).first)
        #expect(story.source == "nasa.gov")
        #expect(story.summary.isEmpty)
        #expect(story.date != nil)
    }

    @Test func discardsUnsafeLinks() throws {
        #expect(!NewsNetwork.allowsFeed(URL(string: "https://news.google.com/rss")!))
        #expect(!NewsNetwork.allowsFeed(URL(string: "https://api.reddit.com/r/Boise/.rss")!))
        #expect(NewsNetwork.allowsFeed(URL(string: "https://www.nasa.gov/news-release/feed/")!))
        let feed = "<rss><channel><item><title>Idaho weather alerts</title><link>javascript:alert(1)</link></item></channel></rss>"
        #expect(try NewsXML.read(Data(feed.utf8), source: NewsSource.defaults[2]).isEmpty)
        #expect(throws: NewsError.self) {
            try NewsXML.read(Data("<html/>".utf8), source: NewsSource.defaults[2])
        }
    }
}

struct NewsTwoUserTests {
    @Test func readingListStaysSealedAndAccountScoped() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstStore = try FileBlobStore(directory: directory.appendingPathComponent("first"))
        let secondStore = try FileBlobStore(directory: directory.appendingPathComponent("second"))
        let firstKey = try ContentRootKey.generate()
        let secondKey = try ContentRootKey.generate()
        let first = NewsLibrary(store: firstStore, rootKey: firstKey)
        let second = NewsLibrary(store: secondStore, rootKey: secondKey)
        let url = URL(string: "https://www.nasa.gov/mission/artemis-ii/")!
        let article = NewsArticle(title: "NASA’s Artemis II mission", summary: "A flight around the Moon.",
                                  source: "NASA", url: url, date: nil)
        _ = try await first.update { $0.saved = [article] }
        #expect(try await first.read().saved == [article])
        #expect(try await second.read().saved.isEmpty)
        let blob = try #require(try firstStore.names().first)
        let data = try #require(try firstStore.read(blob))
        #expect(data.range(of: Data(url.absoluteString.utf8)) == nil)
        let wrongKey = NewsLibrary(store: firstStore, rootKey: secondKey)
        await #expect(throws: (any Error).self) { try await wrongKey.read() }
        await first.close()
        await #expect(throws: CancellationError.self) { try await first.update { $0.saved = [] } }
    }
}

private actor TestNewsNetwork: NewsFetching {
    private var failed = false
    private(set) var discoveryQueries: [String] = []

    func fail() { failed = true }

    func publishers(matching query: String) async throws -> [NewsSource] {
        guard let source = NewsSource.publisher("propublica.org", name: query) else { return [] }
        return [source]
    }

    func feed(_ source: NewsSource) async throws -> [NewsArticle] {
        guard !failed, source == NewsSource.defaults[0] else { throw NewsError.badResponse }
        return [NewsArticle(title: "NASA’s Artemis II mission", summary: "Four astronauts fly around the Moon.",
                            source: source.name, url: URL(string: "https://www.nasa.gov/mission/artemis-ii/")!,
                            date: Date(timeIntervalSince1970: 1_750_000_000), feedURL: source.url)]
    }

    func discover(_ topic: String) async throws -> [NewsArticle] {
        discoveryQueries.append(topic)
        if failed { throw NewsError.rateLimited }
        let isSpace = topic.isEmpty || topic == "Artemis"
        let headline = isSpace ? "Artemis II mission" : "Idaho weather alerts"
        let address = isSpace ? "https://www.nasa.gov/mission/artemis-ii/" : "https://www.weather.gov/boi/"
        return [NewsArticle(title: headline, summary: "", source: "GDELT", url: URL(string: address)!, date: nil)]
    }
}

private final class NewsTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_750_000_000)

    var now: Date { lock.withLock { date } }
    func advance(by interval: TimeInterval) { lock.withLock { date = date.addingTimeInterval(interval) } }
}

extension NewsTests {
    @MainActor
    @Test func askLooksUpTheExactCachedHeadlineAndDropsItOnClose() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = NewsModel(library: NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate()),
                              network: TestNewsNetwork())
        #expect(model.headlinesForAsk(limit: 1).isEmpty)
        await model.refreshHomeTopStories()
        let articles = model.headlinesForAsk(limit: 1)
        let article = try #require(articles.first)
        let id = model.reference(article).id
        #expect(articles.count == 1)
        #expect(model.articleForAsk(id) == article)
        #expect(model.articleForAsk(UUID()) == nil)
        await model.close()
        #expect(model.articleForAsk(id) == nil)
    }

    @MainActor
    @Test func homeLeadHasItsOwnCadenceAndSurvivesDiscoveryFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FileBlobStore(directory: directory)
        let network = TestNewsNetwork()
        let clock = NewsTestClock()
        let model = NewsModel(library: NewsLibrary(store: store, rootKey: try .generate()),
                              network: network, now: { clock.now })
        await model.refreshAhead()
        #expect(await network.discoveryQueries.isEmpty)
        #expect(!model.record.latest.isEmpty)
        await model.refreshHomeTopStories()
        let lead = try #require(model.topStories.first)
        #expect(NewsHomeTile(model: model, size: .small).headlines == [lead])
        await model.refreshHomeTopStories()
        #expect(await network.discoveryQueries == [""])
        await network.fail()
        clock.advance(by: 15 * 60)
        await model.refreshHomeTopStories()
        #expect(await network.discoveryQueries == ["", ""])
        #expect(model.topStories.first == lead)
        await model.refreshHeadlines()
        #expect(await network.discoveryQueries == ["", "", ""])
        #expect(model.topStories.first == lead && !model.record.latest.isEmpty)
        await model.close()
        await model.refreshHomeTopStories()
        #expect(await network.discoveryQueries.count == 3 && model.topStories.isEmpty)
    }
    @MainActor
    @Test func followsAndUnfollowsAPublisherByName() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FileBlobStore(directory: directory)
        let key = try ContentRootKey.generate()
        let library = NewsLibrary(store: store, rootKey: key)
        let model = NewsModel(library: library, network: TestNewsNetwork())
        let publisher = try #require(NewsSource.catalog.first { !NewsSource.defaults.contains($0) })
        await model.load()
        #expect(!model.record.sources.contains(publisher))
        await model.follow(publisher)
        #expect(try await library.read().sources.contains(publisher))
        await model.remove(publisher)
        #expect(try await !library.read().sources.contains(publisher))
    }

    @MainActor
    @Test func websiteLookupSupportsPublishersOutsideTheCatalog() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try ContentRootKey.generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        await model.searchPublishers("ProPublica")
        #expect(model.publisherResults.first?.name == "ProPublica")
        await model.searchPublishers("https://www.propublica.org/")
        let result = try #require(model.publisherResults.first)
        #expect(result.url.host == "propublica.org")
        #expect(!NewsSource.catalog.contains(result))
        await model.follow(result)
        #expect(try await library.read().sources.contains(result))
        await model.remove(result)
        #expect(try await library.read().sources.contains(result) == false)
        #expect(NewsSource.publisher("news.google.com") == nil)
    }

    @MainActor
    @Test func todayShowsDifferentPublishersBeforeRepeats() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try ContentRootKey.generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        let local = NewsArticle(title: "Idaho weather alerts", summary: "", source: "National Weather Service",
                                url: URL(string: "https://www.weather.gov/boi/")!, date: nil)
        let secondAlert = NewsArticle(title: "Idaho mountain forecast", summary: "", source: "National Weather Service",
                                      url: URL(string: "https://www.weather.gov/boi/forecast")!, date: nil)
        let space = NewsArticle(title: "Artemis II mission", summary: "", source: "NASA",
                                url: URL(string: "https://www.nasa.gov/mission/artemis-ii/")!, date: nil)
        _ = try await library.update { $0.latest = [local, secondAlert, space] }
        await model.load()
        #expect(model.todayStories.map(\.title) == [local.title, space.title, secondAlert.title])
    }

    @MainActor
    @Test func topStoriesStaySeparateFromTopicSearch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FileBlobStore(directory: directory)
        let key = try ContentRootKey.generate()
        let network = TestNewsNetwork()
        let model = NewsModel(library: NewsLibrary(store: store, rootKey: key), network: network)
        await model.refreshAhead()
        await model.refreshTopStories()
        #expect(model.todayStories.map(\.title) == ["Artemis II mission"])
        await model.discover("   ")
        #expect(await network.discoveryQueries == [""])
        #expect(!model.discovering && !model.discoveryLoaded)
        let feed = model.record.latest
        let saved = model.record.saved
        await model.discover("Idaho weather")
        #expect(!model.discovering)
        #expect(model.record.latest == feed)
        #expect(model.record.saved == saved)
        #expect(model.discovered.map(\.title) == ["Idaho weather alerts"])
        #expect(model.todayStories.map(\.title) == ["Artemis II mission"])
        await network.fail()
        await model.refreshTopStories(force: true)
        #expect(model.todayStories.map(\.title) == ["Artemis II mission"])
    }

    @MainActor
    @Test func refreshKeepsUsableHeadlinesAndRoutesSearchResults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try FileBlobStore(directory: directory)
        let key = try ContentRootKey.generate()
        let network = TestNewsNetwork()
        let model = NewsModel(library: NewsLibrary(store: store, rootKey: key), network: network)
        let registry = try ModuleRegistry(handlers: [model])
        await model.refreshAhead()
        let hit = try #require(try await model.search("Artemis").first)
        let id = try #require(UUID(uuidString: hit.itemID))
        let ref = ContentRef(module: .news, kind: .newsArticle, id: id, keyRef: .plain, preview: .init(title: hit.title))
        let handler = try #require(registry.handler(for: ref) as? any ArticleLinkProvider)
        #expect(await handler.articleURL(for: ref)?.absoluteString == "https://www.nasa.gov/mission/artemis-ii/")
        #expect(model.notice != nil)
        await network.fail()
        await model.refresh()
        #expect(try await model.search("Artemis").count == 1)
        #expect(model.headlineNotice != nil)
        #expect(!model.headlinesFailedWithoutStories)
        await model.discover("Artemis")
        #expect(model.discovered.map(\.title) == ["NASA’s Artemis II mission"])
        #expect(model.discoveryNotice != nil)
        await model.close()
        #expect(await handler.articleURL(for: ref) == nil)
    }

    @Test func extractsImagesAndMatchesPublisherSubdomains() throws {
        let source = NewsSource.defaults[0]
        let rss = #"<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"><channel><item><title>Image story</title><link>https://www.nasa.gov/mission/artemis-ii/</link><media:content url="https://www.nasa.gov/wp-content/uploads/artemis.jpg" medium="image"/></item></channel></rss>"#
        let parsed = try #require(NewsXML.read(Data(rss.utf8), source: source).first)
        #expect(parsed.imageURL?.absoluteString == "https://www.nasa.gov/wp-content/uploads/artemis.jpg")

        let gdelt = #"{"articles":[{"title":"With photo","url":"https://www.nytimes.com/2026/11/27/us/story.html","domain":"nytimes.com","seendate":"20261127T120000Z","socialimage":"https://static01.nyt.com/images/photo.jpg"}]}"#
        let discovered = try #require(NewsNetwork.discoveryArticles(Data(gdelt.utf8)).first)
        #expect(discovered.imageURL?.absoluteString == "https://static01.nyt.com/images/photo.jpg")
        #expect(NewsNetwork.headline("Trump Says  Super Intelligence , Globalists Scream ... And People Shrug")
            == "Trump Says Super Intelligence, Globalists Scream... And People Shrug")
        #expect(NewsNetwork.headline("Shares fall 3 % : what now ?") == "Shares fall 3%: what now?")
        #expect(NewsNetwork.headline("Node .NET 10 ships") == "Node .NET 10 ships")

        let nyt = try #require(NewsSource.publisher("https://nytimes.com"))
        let bbc = try #require(NewsSource.publisher("https://bbc.com"))
        #expect(NewsNetwork.isSamePublisherSite(URL(string: "https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml")!, as: nyt))
        #expect(NewsNetwork.isSamePublisherSite(URL(string: "https://feeds.bbci.co.uk/news/rss.xml")!, as: bbc))
        #expect(!NewsNetwork.isSamePublisherSite(URL(string: "https://example.com/feed.xml")!, as: nyt))
    }
}


extension NewsTests {
    @MainActor
    @Test func discoveryHitRetainsItsPublisherThroughFeedChangesAndExpiresOnClose() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        await model.discover("Idaho weather")
        let hit = try #require(try await model.search("weather Idaho").first)
        let id = try #require(UUID(uuidString: hit.itemID))
        let ref = ContentRef(module: .news, kind: .newsArticle, id: id, keyRef: .plain, preview: .init(title: hit.title))
        await model.discover("Artemis")
        #expect(!model.discovered.contains { $0.title == hit.title })
        #expect(await model.articleURL(for: ref)?.host == "www.weather.gov")
        _ = try await model.search("Artemis")
        #expect(await model.articleURL(for: ref) == nil)
        await model.close()
        #expect(await model.articleURL(for: ref) == nil)
    }

    @MainActor
    @Test func headlineTileShowsRefreshedTopStoriesWithoutFollowedPublishers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate())
        _ = try await library.update { $0.sources = [] }
        let model = NewsModel(library: library, network: TestNewsNetwork())
        await model.load()
        let tile = NewsHomeTile(model: model, size: .small)
        #expect(tile.headlines.isEmpty)

        await model.refreshHomeTopStories()

        let headline = try #require(tile.headlines.first)
        #expect(headline.title == "Artemis II mission")
        #expect(await model.articleURL(for: model.reference(headline)) == headline.url)
    }

    @MainActor
    @Test func homePhotoAndHeadlineKeepTheSameDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        var story = NewsArticle(title: "Artemis crew briefing", summary: "", source: "NASA",
                                url: try #require(URL(string: "https://www.nasa.gov/briefing/")), date: nil)
        story.imageURL = try #require(URL(string: "https://www.nasa.gov/crew.jpg"))
        let lead = story
        _ = try await library.update { $0.latest = [lead] }
        await model.load()
        var opened: ContentRef?
        let tile = NewsHomeTile(model: model, size: .medium) { opened = $0 }
        let displayed = try #require(tile.headlines.first)
        let artwork = tile.newsThumb(displayed)
        #expect(artwork.article.imageURL == lead.imageURL)
        #expect(artwork.homeScene != nil)
        let tap = try #require(tile.headlineAction(displayed))
        tap()
        let ref = try #require(opened)
        #expect(await model.articleURL(for: ref) == lead.url)
    }

    @MainActor
    @Test func headlineTileUsesItsDisplayedArticlesAtAllSizes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        #expect(NewsHomeTile(model: model, size: .small).headlines.isEmpty)
        let stories = (1...5).map { number in
            NewsArticle(title: "Artemis team briefing \(number)", summary: "", source: "NASA",
                        url: URL(string: "https://www.nasa.gov/briefing/\(number)")!, date: nil)
        }
        _ = try await library.update { $0.latest = stories }
        await model.load()
        let small = NewsHomeTile(model: model, size: .small).headlines
        let medium = NewsHomeTile(model: model, size: .medium).headlines
        let large = NewsHomeTile(model: model, size: .large).headlines
        #expect(small == Array(stories.prefix(1)))
        #expect(medium == Array(stories.prefix(2)))
        #expect(large == Array(stories.prefix(4)))
        for article in large {
            #expect(await model.articleURL(for: model.reference(article)) == article.url)
        }
    }

    @MainActor
    @Test func listenSummaryRequiresNonEmptySummaryAndUsesReferenceAndAttribution() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = NewsLibrary(store: try FileBlobStore(directory: directory), rootKey: try .generate())
        let model = NewsModel(library: library, network: TestNewsNetwork())
        var received: [(NewsArticle, ContentRef)] = []
        model.onListen = { received.append(($0, $1)) }

        let withSummary = NewsArticle(
            title: "Early snowpack holds steady",
            summary: "Mountain sensors report 108% of seasonal median.",
            source: "AP News",
            url: URL(string: "https://example.org/snowpack")!,
            date: nil
        )
        let withoutSummary = NewsArticle(
            title: "Wind advisory along canyon mouths",
            summary: "   \n ",
            source: "NWS Salt Lake City",
            url: URL(string: "https://example.org/wind")!,
            date: nil
        )

        #expect(!model.canListen(to: withoutSummary))
        #expect(NewsModel.listenStory(for: withoutSummary, reference: model.reference(withoutSummary)) == nil)
        model.listenToSummary(of: withoutSummary)
        #expect(received.isEmpty)

        #expect(model.canListen(to: withSummary))
        model.listenToSummary(of: withSummary)
        #expect(received.count == 1)
        let ref = try #require(received.first?.1)
        #expect(ref == model.reference(withSummary))
        let story = try #require(NewsModel.listenStory(for: withSummary, reference: ref))
        #expect(story.attribution == "AP News — Early snowpack holds steady")
        #expect(story.spokenText == "AP News. Early snowpack holds steady. Mountain sensors report 108% of seasonal median.")
        #expect(!story.spokenText.contains("example.org"))
    }
}

@Suite("News sim walkthrough")
struct NewsSimWalkthroughTests {
    @Test func menuTextSummaryIsDropped() {
        let url = URL(string: "https://apod.nasa.gov/apod/ap261214.html")!
        let junk = NewsArticle(
            title: "APOD: 2026 December 14 – Wings of the Seagull Nebula",
            summary: "APOD Science APOD APOD: 2026 December 14 –… Today’s APOD Archive Submissions Index",
            source: "NASA News Releases", url: url, date: nil
        )
        #expect(junk.trimmedSummary.isEmpty)
        let real = NewsArticle(title: "NASA’s Artemis II mission", summary: "  Four astronauts will fly around the Moon. ",
                               source: "NASA", url: url, date: nil)
        #expect(real.trimmedSummary == "Four astronauts will fly around the Moon.")
    }

    @Test @MainActor func weatherWarningWithoutPictureUsesStormScene() {
        let url = URL(string: "https://api.weather.gov/alerts/wind-1")!
        var warning = NewsArticle(
            title: "Wind Advisory",
            summary: "Gusts up to 50 mph.",
            source: "National Weather Service",
            url: url,
            date: nil
        )
        warning.weatherSeverity = "Advisory"
        #expect(NewsHomeTile.newsScene(for: warning) == "storm1")
    }
}
