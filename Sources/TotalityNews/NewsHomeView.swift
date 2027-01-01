import SwiftUI
import TotalityCore
import TotalityUI

public struct NewsHomeView: View {
    private let model: NewsModel
    private let onClose: () -> Void
    private let onOpen: (ContentRef) -> Void
    private let listenBar: (@MainActor () -> AnyView?)?
    @Environment(\.isOffline) private var isOffline
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var searched = ""
    @State private var publisherQuery = ""
    @State private var changingPublishers = Set<URL>()
    /// The Today list as it was when the person scrolled into it, so a refresh can't move it.
    @State private var held: [NewsArticle]?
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
                // The list stays under an open story, so Back finds it where it was.
                ZStack {
                    listScroll
                        .opacity(model.reading == nil ? 1 : 0)
                        .allowsHitTesting(model.reading == nil)
                        .accessibilityHidden(model.reading != nil)
                    if let article = model.reading {
                        ScrollView {
                            storyPage(article)
                                .padding(.horizontal, Space.s4)
                                .padding(.bottom, Space.s4)
                        }
                        .id(article.url)
                    }
                }
            }
            if model.justHidden != nil {
                UndoBar("Story hidden", onUndo: { Task { await model.undoHide(); held = nil } },
                        onDismiss: { model.dismissHidden() })
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
            if model.justRemoved != nil {
                UndoBar("Removed from Saved", onUndo: { Task { await model.undoRemove() } },
                        onDismiss: { model.dismissRemoved() })
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
            if let article = model.reading {
                listenButton(article)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
            if let bar = listenBar?() {
                bar
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
        }
        .background(Backdrop().ignoresSafeArea())
        // While a story is read the app's bar makes way for Listen.
        .hidesModuleBar(model.reading != nil)
        .edgeSwipeBack(model.reading == nil && model.page == .today ? onClose : nil, closesModule: true)
        .onHomeShortcut(.savedNews) { show(.saved) }
        .onHomeShortcut(.searchNews) { show(.search) }
        .foregroundStyle(theme.textPrimary.color)
        .chatShareSheet(item: $chatShare)
        .task {
            await model.load()
            await model.refreshAhead()
        }
        .task {
            await model.load()
            await model.refreshTopStories()
        }
    }

    private var listScroll: some View {
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) { pageContent }
                        .padding(.horizontal, Space.s4)
                        .padding(.bottom, Space.s4)
                }
                .coordinateSpace(name: Self.listSpace)
                .modifier(ScrolledIn { scrolled in
                    guard model.reading == nil, model.page == .today else { return }
                    let stories = model.todayStories
                    held = scrolled && !stories.isEmpty ? held ?? stories : nil
                })
                .refreshable { await reload() }
                .environment(\.newsViewportHeight, viewport.size.height)
                .task {
                    // Back from the publisher's page builds this list again.
                    guard let place = model.place else { return }
                    scroll.scrollTo(place.url, anchor: UnitPoint(x: 0.5, y: place.height))
                }
            }
        }
        .id(model.page)
    }

    static let listSpace = "news-list"

    /// Standing under the field is how the person is told, before the first word leaves; nothing asks.
    static let searchDisclosure = "Your words go to Wikidata and GDELT, not to Totality."

    private var disclosure: some View {
        Text(Self.searchDisclosure)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func show(_ page: NewsModel.Page) {
        model.stopReading()
        held = nil
        model.place = nil
        model.page = page
    }

    @ViewBuilder
    private var header: some View {
        if let article = model.reading {
            ModuleHeader(article.source, subtitle: article.date.map { $0.ago(.numeric, unitsStyle: .wide) },
                         backTitle: "News", onBack: { model.stopReading() }) {
                saveButton(article)
                HeaderMenu("More story options", systemImage: "ellipsis") { storyActions(article) }
            }
        } else if model.page == .today {
            // The front-page header. Home and Ask are in the bar at the foot.
            HStack(spacing: Space.s2) {
                ScreenTitle("News").lineLimit(1).minimumScaleFactor(0.7)
                HeaderButton("Search", systemImage: "magnifyingglass") { show(.search) }
                HeaderButton("Sources", systemImage: "plus") { show(.sources) }
            }
        } else {
            let page = model.page
            ModuleHeader(page == .search ? "Search news" : page == .saved ? "Saved" : "Sources",
                         backTitle: "Back to Today", onBack: { show(.today) })
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        if model.page == .saved || model.page == .sources, let notice = model.notice {
            StateBanner(notice, systemImage: "exclamationmark.triangle")
        }
        switch model.page {
        case .today:
            today
        case .search:
            discover
        case .saved:
            if model.record.saved.isEmpty {
                EmptyCard("Nothing saved yet", systemImage: "bookmark")
            } else {
                list(model.record.saved)
                gdeltCredit(model.record.saved)
            }
        case .sources:
            sources
        }
    }

    private var today: some View {
        let articles = held ?? model.todayStories
        let isLoading = model.loading || model.loadingTopStories
        let failed = model.headlinesFailedWithoutStories
        let lead = articles.first { article in
            article.feedURL?.host?.lowercased() != "api.weather.gov" && article.url.host?.lowercased() != "api.weather.gov"
        }
        let remaining = articles.filter { $0.id != lead?.id }
        let now = Banners(hasStories: !articles.isEmpty, offline: isOffline, isLoading: isLoading,
                          failed: failed, nothingNew: model.nothingNew, notice: model.notice,
                          operationNotice: model.operationNotice)
        return SteadyTop(now, page: !articles.isEmpty) { banners in
            VStack(alignment: .leading, spacing: Space.s4) {
                todayBanners(banners)
                if let lead { topStory(lead) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        FilterPill("For you", isSelected: true) {}
                        FilterPill("Saved", isSelected: false) { show(.saved) }
                        FilterPill("Local", isSelected: false) { show(.sources) }
                    }
                }
                .scrollClipDisabled()
                if !remaining.isEmpty { list(remaining) }
                if articles.isEmpty {
                    if isLoading || !model.hasAttemptedLoad && model.notice == nil {
                        PageShape(.cards)
                    } else if !failed && model.notice == nil {
                        EmptyCard("What do you read?", systemImage: "newspaper") {
                            HeaderPill("Choose sources", isProminent: true) { show(.sources) }
                        }
                    }
                }
                gdeltCredit(articles)
            }
        }
    }

    /// What may appear above the stories. A change waits until the page is at its top.
    private struct Banners: Equatable {
        var hasStories: Bool
        var offline: Bool
        var isLoading: Bool
        var failed: Bool
        var nothingNew: Bool
        var notice: String?
        var operationNotice: String?
    }

    @ViewBuilder
    private func todayBanners(_ now: Banners) -> some View {
        let hasStories = now.hasStories, isLoading = now.isLoading, failed = now.failed
        if hasStories, now.offline {
            OfflineLine()
        } else if hasStories, !isLoading, now.nothingNew {
            FailedRefreshCard(hasSaved: true) { retryHeadlines() }
        } else if hasStories {
            if !isLoading, let notice = now.notice {
                Text(notice)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        } else if failed {
            StateBanner("Headlines couldn't load.", systemImage: "exclamationmark.triangle", retry: { retryHeadlines() })
        } else if let notice = now.operationNotice {
            let retry: (() -> Void)? = isLoading ? nil : { retryHeadlines() }
            StateBanner(notice, systemImage: "exclamationmark.triangle", retry: retry)
        }
    }

    @ViewBuilder
    private func gdeltCredit(_ articles: [NewsArticle]) -> some View {
        if articles.contains(where: { $0.throughGDELT == true }) {
            Link("Some stories via the GDELT Project", destination: URL(string: "https://www.gdeltproject.org/")!)
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.accent.color)
        }
    }

    private func retryHeadlines() {
        Task { await model.refreshHeadlines() }
    }

    private func reload() async {
        guard model.reading == nil else { return }
        switch model.page {
        case .today:
            held = nil
            await model.refreshHeadlines()
        case .search:
            submit()
        case .saved, .sources:
            await model.load()
        }
    }

    // MARK: Search

    private var discover: some View {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let followable = publishers(matching: words)
        let stories = !searched.isEmpty && searched == words && model.discoveryLoaded
            ? model.discovered : model.matchingLocalArticles(for: words)
        return VStack(alignment: .leading, spacing: Space.s3) {
            SearchBox("Publisher or topic", text: $query)
                #if DEBUG
                .onAppear { if let typed = model.debugQuery { query = typed } }
                #endif
                .onSubmit { submit() }
                .onChange(of: words) { _, _ in model.clearPublisherSearch() }
                .task(id: words) { await suggest(words) }
            disclosure
            if model.searchingPublishers { PageShape(.list) }
            if let notice = model.publisherNotice { StateBanner(notice, systemImage: "info.circle") }
            if !words.isEmpty && !followable.isEmpty {
                SectionLabel("Publishers")
                publisherCard(followable)
            }
            if model.discovering { PageShape(.list) }
            if let notice = model.discoveryNotice, searched == words { StateBanner(notice, systemImage: "info.circle") }
            if !stories.isEmpty {
                SectionLabel("Stories")
                list(stories)
                gdeltCredit(stories)
            } else if !searched.isEmpty && searched == words && model.discoveryLoaded && !model.discovering {
                EmptyCard("No stories found", systemImage: "magnifyingglass")
            }
        }
    }

    private func submit() {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        searched = words
        Task { await model.searchOutside(words) }
    }

    private func suggest(_ words: String) async {
        guard words.count >= 3 else { return }
        do { try await Task.sleep(for: Motion.askingPause) } catch { return }
        guard !Task.isCancelled else { return }
        await model.suggestPublishers(words)
    }

    // MARK: Sources

    private func publishers(matching words: String) -> [NewsSource] {
        let local = model.knownPublishers(matching: words)
        var seen = Set(local.map(\.url))
        seen.formUnion(local.compactMap { NewsSource.publisher($0.url.absoluteString)?.url })
        return local + model.publisherResults.filter { seen.insert($0.url).inserted }
    }

    private var sources: some View {
        let words = publisherQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = publishers(matching: words)
        return VStack(alignment: .leading, spacing: Space.s3) {
            SearchBox("Name or web address", text: $publisherQuery)
                .onSubmit { Task { await model.searchPublishers(words) } }
                .onChange(of: words) { _, _ in model.clearPublisherSearch() }
                .task(id: words) { await suggest(words) }
            disclosure
            if model.searchingPublishers { PageShape(.list) }
            if let notice = model.publisherNotice {
                StateBanner(notice, systemImage: "info.circle")
            } else if matching.isEmpty && !model.searchingPublishers {
                EmptyCard("No publishers found", systemImage: "magnifyingglass")
            }
            // The ones followed come first; the rest are suggestions under their own heading.
            let mine = matching.filter { model.follows($0) }
            let others = matching.filter { !model.follows($0) }
            if !mine.isEmpty { publisherCard(mine) }
            if !others.isEmpty {
                SectionLabel("Suggestions", sentenceCase: true)
                publisherCard(others)
            }
        }
    }

    private func publisherCard(_ publishers: [NewsSource]) -> some View {
        card(publishers) { source in
            let followed = model.follows(source)
            HStack(spacing: Space.s3) {
                Image(systemName: "newspaper")
                    .font(Typeface.headline)
                    .foregroundStyle(Theme.current.surface.color)
                    .fixedIcon()
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .background(Theme.current.pine.color, in: .rect(cornerRadius: Radius.sm))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(source.name).font(Typeface.headline)
                    if source.indexedPublisher == true, let domain = source.url.host, domain != source.name {
                        Text(domain).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HeaderPill(followed ? "Following" : "Follow", isProminent: !followed) {
                    changeFollowing(source, follow: !followed)
                }
                .accessibilityLabel(followed ? "Unfollow " + source.name : "Follow " + source.name)
                .disabled(changingPublishers.contains(source.url))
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

    // MARK: Stories

    /// One card of rows with hairlines between them.
    private func card<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    Rectangle().fill(Theme.current.textPrimary.color.opacity(0.08))
                        .frame(height: Space.hairline)
                        .accessibilityHidden(true)
                }
                row(item).padding(.vertical, Space.s3)
            }
        }
        .padding(.horizontal, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func list(_ articles: [NewsArticle]) -> some View {
        card(articles) { article in
            // At the largest sizes: picture above, words below, bookmark under, so nothing squeezes the story.
            let large = typeSize.isAccessibilitySize
            let outer = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
                : AnyLayout(HStackLayout(spacing: Space.s2))
            let inner = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s3))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            outer {
                Button { model.read(article) } label: {
                    inner {
                        NewsStoryArtwork(article: article, featured: false, homeScene: NewsHomeTile.newsScene(for: article), compact: true)
                        VStack(alignment: .leading, spacing: Space.s1) {
                            warning(article)
                            Text(article.title)
                                .font(Typeface.headline)
                                .foregroundStyle(Theme.current.textPrimary.color)
                            Text(byline(article))
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                saveButton(article)
            }
            .contextMenu { storyActions(article) }
            .modifier(NewsPlace(url: article.url, model: model))
            .swipeInCard(
                leading: RowAction(model.isSaved(article) ? "Remove" : "Save", systemImage: "bookmark") {
                    Task { await model.toggleSaved(article) }
                },
                trailing: RowAction("Hide", systemImage: "xmark", role: .destructive) {
                    held = nil
                    Task { await model.hide(article) }
                }
            )
        }
    }

    @ViewBuilder
    private func topStory(_ article: NewsArticle) -> some View {
        if typeSize.isAccessibilitySize {
            largeTopStory(article)
        } else {
            pictureTopStory(article)
        }
    }

    /// The top story at the largest sizes: its words below the picture, never over it.
    private func largeTopStory(_ article: NewsArticle) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Button { model.read(article) } label: {
                VStack(alignment: .leading, spacing: Space.s3) {
                    NewsStoryArtwork(article: article, featured: true, homeScene: NewsHomeTile.newsScene(for: article),
                                     fill: Space.s8 * 3)
                    Text("Top story").font(Typeface.caption.weight(.semibold))
                    Text(article.title).font(Typeface.title)
                    Text(byline(article)).font(Typeface.caption)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(Theme.current.textPrimary.color)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            saveButton(article)
        }
        .itemCard()
        .contextMenu { storyActions(article) }
        .modifier(NewsPlace(url: article.url, model: model))
    }

    private func pictureTopStory(_ article: NewsArticle) -> some View {
        Button { model.read(article) } label: {
            NewsStoryArtwork(article: article, featured: true, homeScene: NewsHomeTile.newsScene(for: article),
                             fill: Space.s8 * 3 + Space.s7)
                .overlay {
                    LinearGradient(colors: [Color.black.opacity(0.35), Color.black.opacity(0.35), Color.black.opacity(0.85)],
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: Radius.card))
                }
                .overlay(alignment: .topLeading) {
                    Text("Top story").font(Typeface.caption.weight(.semibold)).padding(Space.s4)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(article.title).font(Typeface.title).lineLimit(4)
                        Text(byline(article)).font(Typeface.caption)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(Space.s4)
                }
                // White on the darkened picture, whatever the appearance.
                .foregroundStyle(Color.white)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .overlay(alignment: .topTrailing) {
            saveButton(article)
                .background(.thinMaterial, in: Circle())
                .padding(Space.s2)
        }
        .contextMenu { storyActions(article) }
        .modifier(NewsPlace(url: article.url, model: model))
    }

    private func byline(_ article: NewsArticle) -> String {
        article.source + (article.date.map { " · " + $0.ago(.numeric, unitsStyle: .abbreviated) } ?? "")
            + (model.isSaved(article) ? model.kept(article).linkOnly == true ? " · Link only" : " · Saved" : "")
    }

    @ViewBuilder
    private func warning(_ article: NewsArticle) -> some View {
        if let severity = article.weatherSeverity {
            Label(severity, systemImage: "exclamationmark.triangle")
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(severity == "Extreme" || severity == "Severe"
                    ? Theme.current.danger.color : Theme.current.textSecondary.color)
        }
    }

    /// Only what the publisher's feed gave, and a way to their page.
    private func storyPage(_ article: NewsArticle) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let notice = model.operationNotice { StateBanner(notice, systemImage: "exclamationmark.triangle") }
            if article.imageURL != nil || NewsHomeTile.hasSampleScene(article) {
                NewsStoryArtwork(article: article, featured: true, homeScene: NewsHomeTile.newsScene(for: article),
                                 fill: Space.s8 * 4)
            }
            warning(article)
            Text(article.title)
                .font(Typeface.display)
                .accessibilityAddTraits(.isHeader)
            if let text = model.kept(article).text {
                Text(text).font(Typeface.reading()).lineSpacing(Space.s1).textSelection(.enabled)
            } else if !article.trimmedSummary.isEmpty {
                Text(article.trimmedSummary).font(Typeface.reading()).lineSpacing(Space.s1)
            }
            wideButton("Read it at " + article.source, systemImage: "globe") { onOpen(model.reference(article)) }
            gdeltCredit([article])
        }
    }

    @ViewBuilder
    private func listenButton(_ article: NewsArticle) -> some View {
        if model.canListen(to: article) {
            if model.onListen != nil {
                wideButton("Listen", systemImage: "play.fill") { model.listenToSummary(of: article) }
            }
        } else {
            Text("This publisher sent no text to listen to.")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
                .frame(maxWidth: .infinity)
        }
    }

    private func wideButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(maxWidth: .infinity)
                .padding(Space.s4)
                .neumorphic(.raised, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
    }

    @ViewBuilder
    private func storyActions(_ article: NewsArticle) -> some View {
        Button(model.isSaved(article) ? "Remove from Saved" : "Save",
               systemImage: model.isSaved(article) ? "bookmark.fill" : "bookmark") {
            Task { await model.toggleSaved(article) }
        }
        if model.onListen != nil, model.canListen(to: article) {
            Button(model.kept(article).text == nil ? "Listen to summary" : "Listen", systemImage: "play") { model.listenToSummary(of: article) }
        }
        if chatSharePresenter != nil, let request = article.messageShare {
            Button("Send in a chat", systemImage: "square.and.arrow.up") { chatShare = request }
        }
        if let source = model.source(for: article) {
            let followed = model.follows(source)
            Button(followed ? "Unfollow " + source.name : "Follow " + source.name,
                   systemImage: followed ? "minus" : "plus") {
                changeFollowing(source, follow: !followed)
            }
            .disabled(changingPublishers.contains(source.url))
        }
        AskTotalityMenuButton(context: AIAskContext(id: model.reference(article).id.uuidString, module: .news))
        Button("Hide", systemImage: "xmark") {
            held = nil
            model.stopReading()
            Task { await model.hide(article) }
        }
    }

    private func saveButton(_ article: NewsArticle) -> some View {
        let saved = model.isSaved(article)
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
}

extension EnvironmentValues {
    @Entry fileprivate var newsViewportHeight: CGFloat = 0
}

/// Notes where a row sat when it was tapped. `scrollTo` puts that point of the row at the same point of
/// the list, so the share of the free height is what brings it back exactly.
private struct NewsPlace: ViewModifier {
    let url: URL
    let model: NewsModel
    @Environment(\.newsViewportHeight) private var viewport

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { row in
                    let frame = row.frame(in: .named(NewsHomeView.listSpace))
                    Color.clear.preference(key: NewsRowTop.self, value: frame.minY / max(viewport - frame.height, 1))
                }
            }
            .modifier(NewsRowMemory(url: url, model: model))
            .id(url)
    }
}

private struct NewsRowMemory: ViewModifier {
    let url: URL
    let model: NewsModel
    @State private var top = 0.0

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(NewsRowTop.self) { value in
                Task { @MainActor in top = value }
            }
            .simultaneousGesture(TapGesture().onEnded { model.place = (url, min(max(top, 0), 1)) })
    }
}

private struct NewsRowTop: PreferenceKey {
    static let defaultValue = 0.0
    static func reduce(value: inout Double, nextValue: () -> Double) { value = nextValue() }
}

/// Says whether the person has scrolled into the list. Before iOS 18 it says nothing.
private struct ScrolledIn: ViewModifier {
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > Space.s6
            } action: { _, scrolled in
                changed(scrolled)
            }
        } else {
            content
        }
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

    static func hasSampleScene(_ article: NewsArticle) -> Bool {
        #if DEBUG
        return DebugSampleAssets.sceneOverride(for: article.id.absoluteString) != nil
        #else
        return false
        #endif
    }

    static func newsScene(for article: NewsArticle) -> String {
        #if DEBUG
        if let override = DebugSampleAssets.sceneOverride(for: article.id.absoluteString) { return override }
        #endif
        if article.weatherSeverity != nil { return "storm1" }
        return SceneArt.scene(for: article.id.absoluteString)
    }
}
