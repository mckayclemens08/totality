import SwiftUI
import TotalityCore
import TotalityUI

public struct NewsHomeView: View {
    private enum Section: String { case today = "Today", search = "Search", saved = "Saved", following = "Following" }

    private let model: NewsModel
    private let onClose: () -> Void
    private let onOpen: (ContentRef) -> Void
    private let listenBar: (@MainActor () -> AnyView?)?
    @State private var section = Section.today
    @State private var topic = ""
    @State private var publisherQuery = ""
    @State private var changingPublishers = Set<URL>()
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    public init(
        model: NewsModel,
        onClose: @escaping () -> Void,
        onOpen: @escaping (ContentRef) -> Void,
        listenBar: (@MainActor () -> AnyView?)? = nil
    ) {
        self.model = model
        self.onClose = onClose
        self.onOpen = onOpen
        self.listenBar = listenBar
    }

    public var body: some View {
        let theme = Theme.current
        return VStack(spacing: 0) {
            VStack(spacing: Space.s4) {
                header.padding(.horizontal, Space.s4).padding(.top, Space.s2)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        if section == .saved || section == .following, let notice = model.notice {
                            StateBanner(notice, systemImage: "exclamationmark.triangle")
                        }
                        switch section {
                        case .today:
                            today
                        case .search:
                            discover
                        case .saved:
                            if model.record.saved.isEmpty {
                                EmptyCard("Nothing saved yet", systemImage: "bookmark")
                            }
                            rows(model.record.saved)
                        case .following:
                            sources
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s4)
                }
                .id(section)
                .refreshable { await reload() }
            }
            if let bar = listenBar?() {
                bar
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .onHomeShortcut(.savedNews) { section = .saved }
        .onHomeShortcut(.searchNews) { section = .search }
        .foregroundStyle(theme.textPrimary.color)
        .chatShareSheet(item: $chatShare)
        .task { await model.refreshAhead() }
        .task { await model.refreshTopStories() }
    }

    private var header: some View {
        ModuleHeader(
            section == .today ? "News" : section.rawValue,
            backTitle: section == .today ? "Home" : "Back to Today",
            onBack: { if section == .today { onClose() } else { section = .today } }
        ) {
            if section == .today {
                AskTotalityButton(context: AIAskContext(module: .news))
                HeaderButton("Search", systemImage: "magnifyingglass") { section = .search }
                HeaderMenu("More News options", systemImage: "ellipsis") {
                    Button("Saved", systemImage: "bookmark") { section = .saved }
                    Button("Sections", systemImage: "list.bullet") { section = .following }
                }
            } else {
                AskTotalityButton(context: AIAskContext(module: .news))
            }
        }
    }

    private var today: some View {
        let articles = model.todayStories
        let isLoading = model.loading || model.loadingTopStories
        let failed = model.headlinesFailedWithoutStories
        return VStack(alignment: .leading, spacing: Space.s4) {
            Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
            todayBanners(hasStories: !articles.isEmpty, isLoading: isLoading, failed: failed)
            if !articles.isEmpty {
                todayList(articles)
            } else if isLoading {
                LoadingCard("News", status: "Getting headlines")
            } else if !failed && model.notice == nil {
                EmptyCard("No stories yet", systemImage: "newspaper") {
                    HeaderPill("Choose publishers", isProminent: true) { section = .following }
                }
            }
        }
    }

    @ViewBuilder
    private func todayBanners(hasStories: Bool, isLoading: Bool, failed: Bool) -> some View {
        if hasStories {
            if !isLoading, let notice = model.notice {
                Text(notice)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        } else if failed {
            StateBanner("Headlines couldn't load.", systemImage: "exclamationmark.triangle", retry: { retryHeadlines() })
        } else if let notice = model.operationNotice {
            let retry: (() -> Void)? = isLoading ? nil : { retryHeadlines() }
            StateBanner(notice, systemImage: "exclamationmark.triangle", retry: retry)
        }
    }

    @ViewBuilder
    private func todayList(_ articles: [NewsArticle]) -> some View {
        let lead: NewsArticle? = articles.first { article in
            let feedHost = article.feedURL?.host?.lowercased()
            let storyHost = article.url.host?.lowercased()
            return feedHost != "api.weather.gov" && storyHost != "api.weather.gov"
        }
        if let lead { story(lead, featured: true) }
        if articles.contains(where: { $0.throughGDELT == true }) {
            Link("Some stories via the GDELT Project", destination: URL(string: "https://www.gdeltproject.org/")!)
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.accent.color)
        }
        let remaining = articles.filter { $0.id != lead?.id }
        if !remaining.isEmpty {
            if lead != nil {
                SectionLabel("More stories")
            }
            rows(remaining)
        }
    }

    private func retryHeadlines() {
        Task { await model.refreshHeadlines() }
    }

    private func reload() async {
        switch section {
        case .today:
            await model.refreshHeadlines()
        case .search:
            await model.discover(topic)
        case .saved, .following:
            await model.load()
        }
    }

    private var discover: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SearchBox("Search a topic", text: $topic)
                .onSubmit { Task { await model.discover(topic) } }
            Link("Discovery by the GDELT Project", destination: URL(string: "https://www.gdeltproject.org/")!)
                .font(Typeface.caption).foregroundStyle(Theme.current.accent.color)
            Text("Topics go directly to GDELT.").font(Typeface.caption)
            if model.discovering {
                LoadingCard("News", status: "Searching GDELT")
            }
            if let notice = model.discoveryNotice { StateBanner(notice, systemImage: "info.circle") }
            if model.discoveryLoaded && model.discovered.isEmpty && !model.discovering {
                EmptyCard("No stories found", systemImage: "magnifyingglass")
            }
            rows(model.discovered)
        }
    }

    private var sources: some View {
        let query = publisherQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let publishers = NewsSource.catalog + model.record.sources.filter { source in
            !NewsSource.catalog.contains { $0.url == source.url }
        }
        let websiteMatch = NewsSource.publisher(query)?.url
        let local = publishers.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.url.host?.localizedCaseInsensitiveContains(query) == true
                || (websiteMatch != nil && NewsSource.publisher($0.url.absoluteString)?.url == websiteMatch)
        }
        var seen = Set(local.map(\.url))
        seen.formUnion(local.compactMap { NewsSource.publisher($0.url.absoluteString)?.url })
        let matching = local + model.publisherResults.filter { seen.insert($0.url).inserted }
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Publisher name search uses Wikidata as you type.")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
            SearchBox("Publisher name or website", text: $publisherQuery)
                .submitLabel(.done)
                .onChange(of: query) { _, _ in model.clearPublisherSearch() }
                .task(id: query) {
                    guard query.count >= 3 else { return }
                    do { try await Task.sleep(for: Motion.askingPause) } catch { return }
                    guard !Task.isCancelled else { return }
                    await model.searchPublishers(query)
                }
            if model.searchingPublishers { LoadingCard("News", status: "Searching publishers") }
            if let notice = model.publisherNotice {
                StateBanner(notice, systemImage: "info.circle")
            } else if matching.isEmpty && !model.searchingPublishers {
                EmptyCard("No publishers found", systemImage: "magnifyingglass")
            }
            ForEach(matching) { source in
                let followed = model.record.sources.contains { $0.url == source.url }
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(source.name).font(Typeface.headline)
                        if source.indexedPublisher == true, let domain = source.url.host, domain != source.name {
                            Text(domain).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    Spacer()
                    HeaderPill(followed ? "Unfollow" : "Follow", isProminent: !followed) {
                        changeFollowing(source, follow: !followed)
                    }
                    .accessibilityLabel(followed ? "Unfollow " + source.name : "Follow " + source.name)
                    .disabled(changingPublishers.contains(source.url))
                }
                .itemCard()
            }
        }
    }

    private func changeFollowing(_ source: NewsSource, follow: Bool) {
        guard changingPublishers.insert(source.url).inserted else { return }
        Task {
            defer { changingPublishers.remove(source.url) }
            if follow {
                await model.follow(source)
            } else {
                await model.remove(source)
            }
        }
    }

    private func rows(_ articles: some RandomAccessCollection<NewsArticle>) -> some View {
        LazyVStack(alignment: .leading, spacing: Space.s3) {
            ForEach(articles) { article in story(article) }
            if section == .saved && articles.contains(where: { $0.throughGDELT == true }) {
                Link("Some stories via the GDELT Project", destination: URL(string: "https://www.gdeltproject.org/")!)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.accent.color)
            }
        }
    }

    private func story(_ article: NewsArticle, featured: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .top, spacing: Space.s2) {
                Button { onOpen(model.reference(article)) } label: {
                    HStack(alignment: .top, spacing: Space.s3) {
                        storyHeadline(article, featured: featured)
                        if !featured && article.imageURL != nil {
                            NewsStoryArtwork(article: article, featured: false)
                        }
                    }
                }
                .buttonStyle(SoftPress())
                storySaveButton(article)
            }
            if featured && article.imageURL != nil {
                NewsStoryArtwork(article: article, featured: true)
                    .onTapGesture { onOpen(model.reference(article)) }
            }
        }
        .padding(.bottom, Space.s3)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.current.textPrimary.color.opacity(0.08))
                .frame(height: Space.hairline)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .contextMenu {
            if chatSharePresenter != nil, let request = article.messageShare {
                Button("Send in a chat", systemImage: "bubble.left") { chatShare = request }
            }
            if model.onListen != nil, model.canListen(to: article) {
                Button("Listen to summary", systemImage: "headphones") {
                    model.listenToSummary(of: article)
                }
            }
            AskTotalityMenuButton(context: AIAskContext(
                id: model.reference(article).id.uuidString, module: .news
            ))
            if let source = model.source(for: article) {
                let followed = model.record.sources.contains { $0.url == source.url }
                Button(followed ? "Unfollow " + source.name : "Follow " + source.name) {
                    changeFollowing(source, follow: !followed)
                }
                .disabled(changingPublishers.contains(source.url))
            }
        }
    }

    private func storySaveButton(_ article: NewsArticle) -> some View {
        let saved = model.record.saved.contains { $0.url == article.url }
        return Button {
            Task { await model.toggleSaved(article) }
        } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(Typeface.callout)
                .foregroundStyle(saved ? Theme.current.accent.color : Theme.current.textSecondary.color)
                .fixedIcon()
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(saved ? "Remove from Saved" : "Save article")
    }

    private func storyHeadline(_ article: NewsArticle, featured: Bool) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(article.source + (article.date.map { " · " + $0.ago(.numeric, unitsStyle: .abbreviated) } ?? ""))
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary.color)
            if let severity = article.weatherSeverity {
                Label(severity, systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(severity == "Extreme" || severity == "Severe" ? theme.danger.color : theme.textSecondary.color)
            }
            Text(article.title)
                .font(featured ? Typeface.title : Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            let summary = article.trimmedSummary
            if featured && !summary.isEmpty {
                Text(summary)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(4)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

}

/// Encrypted on-device snapshot copy of News' medium Home card (HOME-17).
public struct NewsHomeCopy: Codable, Equatable, Sendable {
    public let title: String
    public let sceneName: String
    public let reference: ContentRef

    public init(title: String, sceneName: String, reference: ContentRef) {
        self.title = title
        self.sceneName = sceneName
        self.reference = reference
    }
}

/// Saved News Home tile rendering the exact live medium card while News loads.
public struct SavedNewsHomeTile: View {
    private let copy: NewsHomeCopy
    private let onOpen: (@MainActor (ContentRef) -> Void)?

    public init(copy: NewsHomeCopy, onOpen: (@MainActor (ContentRef) -> Void)? = nil) {
        self.copy = copy
        self.onOpen = onOpen
    }

    public var body: some View {
        let theme = Theme.current
        HStack(alignment: .center, spacing: Metric.tileGap) {
            VStack(alignment: .leading, spacing: 6) {
                TileHeader("News", systemImage: "newspaper")
                Text(copy.title)
                    .font(.custom("Geist", size: 16, relativeTo: .callout).weight(.semibold))
                    .lineSpacing(1)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            SceneArt(copy.sceneName)
                .frame(width: Metric.homeNewsThumb.width, height: Metric.homeNewsThumb.height)
                .clipped()
                .clipShape(.rect(cornerRadius: Radius.sm))
                .accessibilityHidden(true)
        }
        .tileLink(copy.title, action: onOpen.map { open in { open(copy.reference) } })
        .foregroundStyle(theme.textPrimary.color)
        .tilePadding()
    }
}

extension NewsModel {
    public var homeCopy: NewsHomeCopy? {
        guard let article = todayStories.first else { return nil }
        return NewsHomeCopy(
            title: article.title,
            sceneName: NewsHomeTile.newsScene(for: article),
            reference: reference(article)
        )
    }
}

public struct NewsHomeTile: View {
    let model: NewsModel
    let size: TileSize

    let onOpen: (@MainActor (ContentRef) -> Void)?

    public init(model: NewsModel, size: TileSize, onOpen: (@MainActor (ContentRef) -> Void)? = nil) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    var headlines: [NewsArticle] {
        Array(model.todayStories.prefix(size == .small ? 1 : size == .medium ? 2 : 4))
    }

    public var body: some View {
        let theme = Theme.current
        Group {
            if size == .medium, let article = headlines.first {
                // Approved mockup (2026-12-26): headline 2–3 lines left + 104×86 rounded-12 picture right.
                HStack(alignment: .center, spacing: Metric.tileGap) {
                    VStack(alignment: .leading, spacing: 6) {
                        TileHeader("News", systemImage: "newspaper")
                        Text(article.title)
                            .font(.custom("Geist", size: 16, relativeTo: .callout).weight(.semibold))
                            .lineSpacing(1)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    newsThumb(article)
                }
                .tileLink(article.title, action: headlineAction(article))
            } else {
                VStack(alignment: .leading, spacing: Space.s2) {
                    TileHeader("News", systemImage: "newspaper")
                    if headlines.isEmpty {
                        Text("Your headlines").font(Typeface.tileDetail)
                    } else {
                        ForEach(headlines) { article in
                            let ref = model.reference(article)
                            Text(article.title).font(Typeface.tileDetail).lineLimit(size == .small ? 2 : 1)
                                .tileLink(article.title, action: onOpen.map { open in { open(ref) } })
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .tilePadding()
    }

    func headlineAction(_ article: NewsArticle) -> (@MainActor () -> Void)? {
        guard let onOpen else { return nil }
        let ref = model.reference(article)
        return { onOpen(ref) }
    }

    func newsThumb(_ article: NewsArticle) -> NewsStoryArtwork {
        NewsStoryArtwork(article: article, featured: false, homeScene: Self.newsScene(for: article))
    }

    static func newsScene(for article: NewsArticle) -> String {
        #if DEBUG
        if let override = DebugSampleAssets.sceneOverride(for: article.id.absoluteString) { return override }
        #endif
        if article.weatherSeverity != nil { return "storm1" }
        return SceneArt.scene(for: article.id.absoluteString)
    }
}
