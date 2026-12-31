import SwiftUI
import TotalityUI

/// Search results in Totality's own design, not a web page.
struct WebResultsView: View {
    let model: WebModel
    let tab: WebTab

    var body: some View {
        VStack(spacing: Space.s2) {
            matches
            FilterPills(WebCategory.allCases, selection: Binding(get: { tab.search.category }, set: { model.choose($0) })) { $0.label }
                .padding(.horizontal, Space.s4)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The person's own bookmarks and history that match, found on this device.
    @ViewBuilder private var matches: some View {
        let found = Array(model.suggestions(for: tab.search.query).prefix(2))
        if !found.isEmpty {
            WebRowCard(items: found) { suggestion in
                WebLinkRow(systemImage: suggestion.isBookmark ? "bookmark" : "clock", title: suggestion.title) {
                    model.open(suggestion.url)
                }
            }
            .padding(.horizontal, Space.s4)
        }
    }

    @ViewBuilder private var content: some View {
        let search = tab.search
        switch search.phase {
        case .searching:
            LoadingCard("Web", status: "Searching").padding(.horizontal, Space.s4)
        case .failed(let error):
            failure(error)
        case .done where search.results.isEmpty:
            WebMessage(
                systemImage: "magnifyingglass", title: "No matches", detail: "Nothing came back for this search.",
                alternative: publicSearch
            )
        case .done:
            results
        }
    }

    /// The words for each way a search fails, the same for the whole screen and for a next page.
    static func words(for error: WebSearchError) -> (image: String, title: String, detail: String) {
        switch error {
        case .signedOut: ("person.crop.circle.badge.exclamationmark", "Sign in to search", "Search runs on your server, so it needs your Totality sign-in.")
        case .limitReached: ("hourglass", "That's a lot of searches", "There's a limit for each account. Try again in a little while.")
        case .offline: ("wifi.slash", "You're offline", "Check your connection and try again.")
        case .unavailable: ("exclamationmark.magnifyingglass", "Search is down", "The search didn't get an answer.")
        }
    }

    private func failure(_ error: WebSearchError) -> some View {
        let shown = Self.words(for: error)
        return WebMessage(
            systemImage: shown.image, title: shown.title, detail: shown.detail, isProblem: true,
            action: error == .signedOut ? nil : tryAgain,
            alternative: error == .offline ? nil : publicSearch
        )
    }

    private var tryAgain: WebMessageAction {
        WebMessageAction(label: "Retry") { model.retry() }
    }

    private var publicSearch: WebMessageAction {
        WebMessageAction(label: "Search on DuckDuckGo", note: "DuckDuckGo's site will see your device's address.") {
            model.openOnPublicSearch()
        }
    }

    private var results: some View {
        let theme = Theme.current
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s4) {
                if tab.search.partial {
                    Text("A search engine stopped answering, so there may be fewer results.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if tab.search.category == .images {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s3), GridItem(.flexible())], spacing: Space.s3) {
                        ForEach(tab.search.results) { imageResult($0) }
                    }
                } else if tab.search.category == .videos {
                    ForEach(tab.search.results) { video($0) }
                } else {
                    WebRowCard(items: tab.search.results) { result in
                        WebLinkRow(systemImage: nil, title: result.title, detail: result.site, about: result.snippet) {
                            model.open(result.url)
                        }
                    }
                }
                if let error = tab.search.moreFailed {
                    let shown = Self.words(for: error)
                    StateBanner(shown.title, systemImage: shown.image, detail: shown.detail,
                                retry: error == .signedOut ? nil : { model.loadMore() })
                } else if tab.search.canLoadMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .onAppear { model.loadMore() }
                        .accessibilityLabel("Loading more")
                }
                Text(WebCopy.notEncrypted)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.top, Space.s3)
            }
            .frame(maxWidth: Space.s8 * 10, alignment: .leading)
            .padding(Space.s4)
            .frame(maxWidth: .infinity)
        }
    }

    private func video(_ result: WebResult) -> some View {
        let theme = Theme.current
        return Button {
            model.open(result.url)
        } label: {
            HStack(alignment: .top, spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(result.site)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    Text(result.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.leading)
                    if !result.snippet.isEmpty {
                        Text(result.snippet)
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
                if let thumbnail = result.thumbnail {
                    WebThumbnailView(model: model, thumbnail: thumbnail)
                        .frame(width: Space.s8 * 1.5, height: Space.s8)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func imageResult(_ result: WebResult) -> some View {
        let theme = Theme.current
        return Button {
            model.open(result.url)
        } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                Group {
                    if let thumbnail = result.thumbnail {
                        WebThumbnailView(model: model, thumbnail: thumbnail)
                    } else {
                        Rectangle().fill(theme.surfaceSunken.color)
                    }
                }
                .frame(height: Space.s8 * 2)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                Text(result.site)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(result.title)
    }
}

/// Loads through the server, so it can't use `AsyncImage`.
private struct WebThumbnailView: View {
    let model: WebModel
    let thumbnail: WebThumbnail

    @Environment(\.displayScale) private var scale
    @State private var bytes: Data?

    var body: some View {
        Rectangle().fill(Theme.current.surfaceSunken.color)
            .overlay {
                GeometryReader { proxy in
                    if let bytes {
                        DownsampledImage(data: bytes, maxPixels: max(proxy.size.width, proxy.size.height) * scale)
                    }
                }
            }
            .task(id: thumbnail) {
                bytes = nil
                let data = await model.thumbnail(thumbnail)
                if !Task.isCancelled { bytes = data }
            }
            .accessibilityHidden(true)
    }
}

enum WebCopy {
    static let notEncrypted = "Web searches aren't end-to-end encrypted. They go to your server through Cloudflare, and your server keeps no record of them."
    static let downloads = "Downloads stay on this device and aren't backed up. Totality doesn't encrypt them until you open one in the Reader."
    static let keepsNothing = "Bookmarks, history, downloads, and site sign-ins are kept only for the account that owns this device. Nothing you do here now is kept."
    static var permissions: String {
        let start = "Sites ask before using your camera, microphone, or location."
        if #available(iOS 27.0, macOS 27.0, *) {
            return start + " Your answer is kept for that site on this iPhone until you forget it. A private tab keeps none."
        }
        return start + " Camera and microphone answers are kept for that site until you forget them. iOS looks after location answers. A private tab keeps none."
    }
    static let blockingCredit = "Blocking uses EasyList and EasyPrivacy, © the EasyList authors, adapted to whole-site rules under CC BY-SA 3.0."
    static let privateTab = "This tab keeps no history, cookies, or site data once it's closed. Sites you open still see your device's address."
}
