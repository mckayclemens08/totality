import CryptoKit
import Foundation
import Observation
import TotalityCore

@MainActor
@Observable
public final class NewsModel: ModuleSearcher, ModuleRefresher, ArticleLinkProvider {
    /// The page and story in the model, so a visit to the publisher comes back to the same one (NEWS-05).
    enum Page: Hashable { case today, search, saved, sources }
    var page = Page.today
    var reading: NewsArticle?
    private(set) var justHidden: NewsArticle?
    private(set) var justRemoved: NewsArticle?
    /// The row the person opened a story from and how far down it sat, so the list comes back there.
    @ObservationIgnored var place: (url: URL, height: Double)?
    /// Reads a publisher's page when a story is saved. The app lends Web's.
    @ObservationIgnored public var articleReader: (any ArticleReading)?
    /// Keeps the open story's publisher link valid after a refresh drops it from the feeds.
    private var readingLinks: [UUID: URL] = [:]
    #if DEBUG
    /// Sample news stays in memory: nothing is read from the account or asked of a service.
    var isSample = false
    /// What the sample's search box holds.
    var debugQuery: String?
    #endif
    public nonisolated let module = ModuleID.news
    public nonisolated let kinds: Set<ContentKind> = [.newsArticle]
    var record = NewsRecord()
    private(set) var discovered: [NewsArticle] = []
    var topStories: [NewsArticle] = []
    private(set) var loadingTopStories = false
    private(set) var loading = false
    public private(set) var hasAttemptedLoad = false
    public var isLoading: Bool { loading || loadingTopStories }
    private(set) var topStoriesFailed = false
    /// No source at all answered the last refresh.
    private(set) var sourcesFailed = false
    /// Nothing new could be had: every source failed, or with none chosen, the top stories did.
    var nothingNew: Bool { record.sources.isEmpty ? topStoriesFailed : sourcesFailed }
    private(set) var discovering = false
    private(set) var discoveryLoaded = false
    @ObservationIgnored public var onListen: ((NewsArticle, ContentRef) -> Void)?
    private(set) var publisherResults: [NewsSource] = []
    private(set) var searchingPublishers = false
    private(set) var publisherNotice: String?
    private var publisherSearchID = UUID()
    private(set) var operationNotice: String?
    private(set) var headlineNotice: String?
    var notice: String? { operationNotice ?? headlineNotice }
    private(set) var discoveryNotice: String?
    private let library: NewsLibrary
    private let network: any NewsFetching
    private let now: @Sendable () -> Date
    private static let refreshInterval: TimeInterval = 15 * 60
    private var lastRefresh: Date?
    private var lastTopStoriesRequest: Date?
    private var active = true
    /// Keeps the last query's publisher destinations valid if a feed refresh replaces its articles.
    private var searchLinks: [UUID: URL] = [:]

    public convenience init(library: NewsLibrary) {
        self.init(library: library, network: NewsNetwork())
    }

    init(library: NewsLibrary, network: any NewsFetching, now: @escaping @Sendable () -> Date = Date.init) {
        self.library = library
        self.network = network
        self.now = now
    }

    public func load() async {
        guard active else { return }
        #if DEBUG
        if isSample { return }
        #endif
        do {
            let loaded = try await library.read()
            if active {
                record = loaded
                if topStories.isEmpty { topStories = loaded.top ?? [] }
            }
        } catch {
            if active { operationNotice = "Your News library couldn’t be opened." }
        }
    }

    public func close() async {
        active = false
        searchLinks = [:]
        record = NewsRecord(sources: [])
        discovered = []
        topStories = []
        reading = nil
        justHidden = nil
        justRemoved = nil
        place = nil
        readingLinks = [:]
        page = .today
        publisherResults = []
        publisherNotice = nil
        await library.close()
    }

    public func refreshAhead() async { await refresh(force: false) }

    /// Home asks on its foreground beat. Background refresh continues to read only publisher feeds.
    public func refreshHomeTopStories() async { await refreshTopStories() }

    func refreshHeadlines() async {
        async let feeds: Void = refresh()
        async let lead: Void = refreshTopStories(force: true)
        _ = await (feeds, lead)
    }

    func refresh(force: Bool = true) async {
        #if DEBUG
        if isSample { return }
        #endif
        guard active, !loading, force || lastRefresh.map({ now().timeIntervalSince($0) >= Self.refreshInterval }) != false else { return }
        loading = true
        defer {
            loading = false
            hasAttemptedLoad = true
        }
        await load()
        let sources = record.sources
        let completed = await fetch(sources)
        guard active, !Task.isCancelled else { return }
        let failed = sources.count - completed.count
        do {
            let result = try await library.update { record in
                // A feed that answers with nothing keeps what it gave last time. No weather alerts is real news.
                let refreshed = Set(record.sources.filter { source in
                    completed[source].map { !$0.isEmpty || source.url.host == "api.weather.gov" } ?? false
                }.map(\.url))
                let fresh = record.sources.flatMap { completed[$0] ?? [] }
                let cached = record.latest.filter { article in article.feedURL.map { !refreshed.contains($0) } ?? false }
                record.latest = Self.unique(fresh + cached)
            }
            guard active else { return }
            record = result
            lastRefresh = now()
            sourcesFailed = !sources.isEmpty && completed.isEmpty
            headlineNotice = failed == 0 ? nil : "\(failed) news source\(failed == 1 ? "" : "s") couldn’t refresh."
            operationNotice = nil
        } catch {
            if active {
                headlineNotice = "News couldn’t update the local library."
                operationNotice = nil
            }
        }
    }

    private func fetch(_ sources: [NewsSource]) async -> [NewsSource: [NewsArticle]] {
        let network = network
        var updates: [NewsSource: [NewsArticle]] = [:]
        for start in stride(from: 0, to: sources.count, by: 4) {
            guard active, !Task.isCancelled else { break }
            let end = min(start + 4, sources.count)
            let batch = await withTaskGroup(of: (NewsSource, [NewsArticle]?).self) { group in
                for source in sources[start..<end] {
                    group.addTask { (source, try? await network.feed(source)) }
                }
                var results: [NewsSource: [NewsArticle]] = [:]
                for await (source, articles) in group { results[source] = articles }
                return results
            }
            updates.merge(batch) { _, fresh in fresh }
        }
        return updates
    }

    func refreshTopStories(force: Bool = false) async {
        #if DEBUG
        if isSample { return }
        #endif
        guard active, !loadingTopStories, !discovering,
              force || lastTopStoriesRequest.map({ now().timeIntervalSince($0) >= Self.refreshInterval }) != false else { return }
        lastTopStoriesRequest = now()
        loadingTopStories = true
        defer {
            loadingTopStories = false
            hasAttemptedLoad = true
        }
        do {
            let stories = try await network.discover("")
            guard active, !Task.isCancelled else { return }
            topStoriesFailed = false
            let top = Array(Self.unique(stories).prefix(4))
            guard !top.isEmpty else { return }
            // What was saved last time is read first, so writing the new stories can't lose it.
            await load()
            topStories = top
            // Quietly: keeping them is no reason to clear or raise a notice.
            if let kept = try? await library.update({ $0.top = top }), active { record = kept }
        } catch {
            if active && !Task.isCancelled { topStoriesFailed = true }
        }
    }

    func discover(_ topic: String) async {
        let query = String(topic.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard active, !discovering, !query.isEmpty, !Task.isCancelled else { return }
        discovering = true
        discoveryNotice = nil
        defer { discovering = false }
        let localMatches = matchingLocalArticles(for: query)
        do {
            let articles = try await network.discover(query)
            guard active, !Task.isCancelled else { return }
            discovered = Self.unique(articles + localMatches)
            discoveryLoaded = true
        } catch NewsError.rateLimited {
            if active, !Task.isCancelled {
                if !localMatches.isEmpty {
                    discovered = localMatches
                    discoveryLoaded = true
                    discoveryNotice = "Showing matching stories from your library — GDELT is busy right now."
                } else {
                    discoveryNotice = "GDELT is busy. Wait a moment, then search again."
                }
            }
        } catch {
            if active, !Task.isCancelled {
                if !localMatches.isEmpty {
                    discovered = localMatches
                    discoveryLoaded = true
                    discoveryNotice = "Showing matching stories from your library."
                } else {
                    discoveryNotice = "GDELT couldn’t load this topic. Try again."
                }
            }
        }
    }

    /// Publisher names as the person types; the line under the field says where the words go.
    func suggestPublishers(_ query: String) async {
        await searchPublishers(query)
    }

    /// A submitted search.
    func searchOutside(_ query: String) async {
        async let publishers: Void = searchPublishers(query)
        async let stories: Void = discover(query)
        _ = await (publishers, stories)
    }

    /// Followed and built-in publishers that match, found on this phone.
    func knownPublishers(matching query: String) -> [NewsSource] {
        let all = NewsSource.catalog + record.sources.filter { source in
            !NewsSource.catalog.contains { $0.url == source.url }
        }
        guard !query.isEmpty else { return all }
        let website = NewsSource.publisher(query)?.url
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.url.host?.localizedCaseInsensitiveContains(query) == true
                || (website != nil && NewsSource.publisher($0.url.absoluteString)?.url == website)
        }
    }

    func read(_ article: NewsArticle) {
        reading = article
        readingLinks[reference(article).id] = article.url
    }

    func stopReading() { reading = nil }

    func isSaved(_ article: NewsArticle) -> Bool { record.saved.contains { $0.url == article.url } }

    func follows(_ source: NewsSource) -> Bool { record.sources.contains { $0.url == source.url } }

    func hide(_ article: NewsArticle) async {
        justHidden = article
        await change { record in
            record.hidden = Array(([article.url] + (record.hidden ?? []).filter { $0 != article.url }).prefix(500))
        }
    }

    func undoHide() async {
        guard let article = justHidden else { return }
        justHidden = nil
        await change { $0.hidden?.removeAll { $0 == article.url } }
    }

    func dismissHidden() { justHidden = nil }

    func matchingLocalArticles(for query: String) -> [NewsArticle] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        return Self.unique((record.latest + record.saved + topStories).filter { article in
            let haystack = "\(article.title) \(article.source) \(article.summary)"
            return terms.allSatisfy { SearchText.find($0, in: haystack) != nil }
        })
    }

    func clearPublisherSearch() {
        publisherSearchID = UUID()
        publisherNotice = nil
        publisherResults = []
        searchingPublishers = false
    }

    func searchPublishers(_ text: String) async {
        let query = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        clearPublisherSearch()
        let requestID = publisherSearchID
        guard active, !query.isEmpty else { return }
        if let publisher = NewsSource.publisher(query) {
            publisherResults = [publisher]
            return
        }
        searchingPublishers = true
        defer { if publisherSearchID == requestID { searchingPublishers = false } }
        do {
            let matches = try await network.publishers(matching: query)
            if active, publisherSearchID == requestID, !Task.isCancelled { publisherResults = matches }
        } catch {
            if active, publisherSearchID == requestID, !Task.isCancelled {
                publisherNotice = "Publisher search is unavailable. Try the publisher’s website."
            }
        }
    }

    func follow(_ source: NewsSource) async {
        guard NewsSource.catalog.contains(source) || (source.indexedPublisher == true && NewsSource.publisher(source.url.absoluteString) != nil) else { return }
        await change { record in
            if !record.sources.contains(where: { $0.url == source.url }) {
                record.sources.append(source)
            }
        }
        guard active, record.sources.contains(where: { $0.url == source.url }) else { return }
        do {
            let headlines = try await network.feed(source)
            guard active, !Task.isCancelled else { return }
            await change { record in
                guard record.sources.contains(where: { $0.url == source.url }) else { return }
                record.latest = Self.unique(headlines + record.latest)
            }
        } catch {
            if active, !Task.isCancelled { operationNotice = "You’re following " + source.name + ". Its headlines couldn’t load yet." }
        }
    }

    func source(for article: NewsArticle) -> NewsSource? {
        let publishers = record.sources + NewsSource.catalog
        if let feedURL = article.feedURL, let followed = publishers.first(where: { $0.url == feedURL }) {
            return followed
        }
        guard let publisher = NewsSource.publisher(article.url.absoluteString, name: article.source) else { return nil }
        return publishers.first { NewsSource.publisher($0.url.absoluteString)?.url == publisher.url } ?? publisher
    }

    func remove(_ source: NewsSource) async {
        await change { record in
            record.sources.removeAll { $0.url == source.url }
            record.latest.removeAll { $0.feedURL == source.url }
        }
    }

    /// Saved at once. The article follows, and if it can't, the link stays.
    func toggleSaved(_ article: NewsArticle) async {
        if let kept = record.saved.first(where: { $0.url == article.url }) {
            justRemoved = kept
            await change { $0.saved.removeAll { $0.url == article.url } }
            return
        }
        justRemoved = nil
        var saved = article
        saved.text = article.text ?? article.feedText
        saved.feedText = nil
        saved.linkOnly = nil
        let entry = saved
        await change { record in
            if !record.saved.contains(where: { $0.url == entry.url }) { record.saved.insert(entry, at: 0) }
        }
        await keepText(of: entry)
    }

    /// One story's text is capped by the reader; all of them together stay small enough to sync.
    nonisolated static let maxKeptCharacters = 1_000_000

    private func keepText(of article: NewsArticle) async {
        var text = article.text
        if text == nil {
            guard let articleReader, isSaved(article) else { return }
            text = await articleReader.articleText(at: article.url)
        }
        let found = text
        await change { record in
            guard let index = record.saved.firstIndex(where: { $0.url == article.url }) else { return }
            let others = record.saved.reduce(0) { $0 + ($1.url == article.url ? 0 : $1.text?.count ?? 0) }
            let fits = found.map { others + $0.count <= Self.maxKeptCharacters } ?? false
            record.saved[index].text = fits ? found : nil
            record.saved[index].linkOnly = fits ? nil : true
        }
    }

    func undoRemove() async {
        guard let article = justRemoved else { return }
        justRemoved = nil
        await change { record in
            if !record.saved.contains(where: { $0.url == article.url }) { record.saved.insert(article, at: 0) }
        }
    }

    func dismissRemoved() { justRemoved = nil }

    /// The saved copy of a story, which carries its article, or the story as it came.
    func kept(_ article: NewsArticle) -> NewsArticle { record.saved.first { $0.url == article.url } ?? article }

    private func change(_ update: @Sendable (inout NewsRecord) -> Void) async {
        guard active else { return }
        do {
            let result = try await library.update(update)
            if active { record = result; operationNotice = nil }
        } catch {
            if active { operationNotice = "Your News changes couldn’t be saved." }
        }
    }

    private nonisolated static func unique(_ articles: [NewsArticle]) -> [NewsArticle] {
        var seen = Set<URL>()
        let ordered = articles.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return Array(ordered.filter { seen.insert($0.url).inserted }.prefix(500))
    }

    public struct ListenStory: Equatable, Sendable {
        public let ref: ContentRef
        public let attribution: String
        public let spokenText: String
    }

    private nonisolated static let maxSpokenSummaryCharacters = 8_000

    /// Attribution and publisher summary formatted for on-device Listen playback. Nil when the
    /// publisher didn't supply any summary text.
    public nonisolated static func listenStory(for article: NewsArticle, reference ref: ContentRef) -> ListenStory? {
        let source = article.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = article.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = article.trimmedSummary
        let full = article.text ?? ""
        guard !full.isEmpty || !summary.isEmpty else { return nil }
        let cleanTitle = title.isEmpty ? "News story" : title
        let attribution = source.isEmpty ? cleanTitle : "\(source) — \(cleanTitle)"
        let boundedSummary = full.isEmpty ? String(summary.prefix(maxSpokenSummaryCharacters)) : full
        let parts = [source, cleanTitle, boundedSummary].filter { !$0.isEmpty }
        return ListenStory(ref: ref, attribution: attribution, spokenText: parts.joined(separator: ". "))
    }

    public func canListen(to article: NewsArticle) -> Bool {
        active && (kept(article).text != nil || !article.trimmedSummary.isEmpty)
    }

    public func listenToSummary(of article: NewsArticle) {
        guard canListen(to: article) else { return }
        onListen?(kept(article), reference(article))
    }

    public func reference(_ article: NewsArticle) -> ContentRef {
        let hash = Array(SHA256.hash(data: Data(article.url.absoluteString.utf8)).prefix(16))
        let id = UUID(uuid: (hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
                             hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]))
        return ContentRef(module: .news, kind: .newsArticle, id: id, keyRef: .plain, preview: .init(title: article.title))
    }

    /// Ask uses only the articles already loaded on this device.
    public func articleForAsk(_ id: UUID) -> NewsArticle? {
        guard active else { return nil }
        return articles.first { reference($0).id == id }
    }

    public func headlinesForAsk(limit: Int) -> [NewsArticle] {
        guard active else { return [] }
        return Array(todayStories.prefix(limit))
    }

    public func articleURL(for ref: ContentRef) async -> URL? {
        guard active, ref.module == module, ref.kind == .newsArticle, ref.keyRef == .plain else { return nil }
        let url = readingLinks[ref.id] ?? searchLinks[ref.id] ?? articles.first(where: { reference($0).id == ref.id })?.url
        guard let url, Self.isPublisherLink(url) else { return nil }
        return url
    }

    private static func isPublisherLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    #if DEBUG
    /// `-show news -as STATE`: the real screens, with nothing asked of the account or a publisher.
    public func applyDebugState(_ state: String) {
        isSample = true
        hasAttemptedLoad = true
        switch state {
        case "offline":
            headlineNotice = "\(record.sources.count) news sources couldn’t refresh."
            return
        case "failed":
            (sourcesFailed, topStoriesFailed) = (true, true)
            return
        case "loading", "empty":
            record = NewsRecord(sources: [])
            topStories = []
            discovered = []
        default:
            return
        }
        loading = state == "loading"
        hasAttemptedLoad = state != "loading"
    }
    #endif

    var headlinesFailedWithoutStories: Bool {
        !loading && !loadingTopStories && todayStories.isEmpty && (headlineNotice != nil || topStoriesFailed)
    }

    public var todayStories: [NewsArticle] {
        var seen = Set<URL>()
        // The weather service issues one alert per zone, each with its own link but the same words; one
        // is enough (sim walkthrough 2026-12-14: the same advisory three times).
        var headlines = Set<String>()
        let hidden = Set(record.hidden ?? [])
        let unique = (topStories + record.latest).filter {
            !hidden.contains($0.url) && seen.insert($0.url).inserted && headlines.insert("\($0.source.lowercased())|\($0.title.lowercased())").inserted
        }
        var publishers = Set<String>()
        var first: [NewsArticle] = []
        var rest: [NewsArticle] = []
        for article in unique {
            if publishers.insert(article.source.lowercased()).inserted {
                first.append(article)
            } else {
                rest.append(article)
            }
        }
        return first + rest
    }

    private var articles: [NewsArticle] { record.saved + todayStories + discovered }

    public func search(_ query: String) async throws -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard active, !terms.isEmpty else { return [] }
        try Task.checkCancellation()
        var seen = Set<URL>()
        let matches = articles.filter { article in
            Self.isPublisherLink(article.url)
                && terms.allSatisfy { SearchText.find($0, in: article.title + " " + article.source) != nil }
                && seen.insert(article.url).inserted
        }.prefix(30)
        var links: [UUID: URL] = [:]
        let hits = matches.map { article in
            let id = reference(article).id
            links[id] = article.url
            return SearchHit(module: .news, itemID: id.uuidString, title: article.title, detail: article.source)
        }
        try Task.checkCancellation()
        searchLinks = links
        return hits
    }
}
