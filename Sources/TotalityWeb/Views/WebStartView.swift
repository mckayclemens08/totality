import SwiftUI
import TotalityUI

/// How a site without a picture of its own looks: a color and a drawn landscape picked by its name, so it
/// looks the same every time.
enum WebSiteArt {
    static func color(of url: URL) -> Color {
        let theme = Theme.current
        let colors = [theme.blue, theme.pine, theme.plum, theme.clay, theme.teal, theme.gold]
        let seed = (url.host() ?? url.absoluteString).utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        return colors[Int(seed % UInt64(colors.count))].color
    }

    static func scene(of url: URL) -> String { SceneArt.scene(for: url.host() ?? url.absoluteString) }
}

/// A new tab: the other open tabs and bookmarks to go to.
struct WebStartView: View {
    let model: WebModel
    let isPrivate: Bool
    let onAll: () -> Void
    @Environment(\.isOffline) private var isOffline
    @Environment(\.dynamicTypeSize) private var typeSize

    private var open: [WebTab] {
        Array(model.tabs.filter { !$0.isPrivate && $0.showing == .page }.suffix(Self.tiles).reversed())
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Space.s5) {
                if isOffline {
                    OfflineLine()
                } else if model.libraryFailed {
                    FailedRefreshCard("Your bookmarks and history couldn’t be opened", detail: nil) { Task { await model.load() } }
                }
                if isPrivate {
                    message("Private tab", image: "eye.slash", detail: WebCopy.privateTab)
                } else {
                    if model.keepsNothing {
                        message("Search the web", image: "globe", detail: WebCopy.keepsNothing)
                    } else if model.bookmarks.isEmpty, open.isEmpty {
                        message("Search the web", image: "globe", detail: nil)
                    }
                    if !open.isEmpty {
                        LazyVGrid(columns: WebTabTile.columns(for: typeSize), spacing: Space.s4) {
                            ForEach(open) { tab in
                                WebTabTile(tab: tab) { model.resume(tab) }
                            }
                        }
                    }
                    // Nothing to head before the first bookmark; history is still on the bar below.
                    if !model.bookmarks.isEmpty {
                        HStack {
                            SectionLabel("Bookmarks")
                            Spacer(minLength: 0)
                            Button("All", action: onAll)
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                                .buttonStyle(TextPress())
                                .accessibilityLabel("All bookmarks and history")
                        }
                        WebRowCard(items: Array(model.bookmarks.prefix(Self.shown))) { bookmark in
                            WebLinkRow(
                                systemImage: "globe", color: WebSiteArt.color(of: bookmark.url), title: bookmark.displayTitle,
                                detail: bookmark.url.host() ?? bookmark.url.absoluteString
                            ) { model.open(bookmark.url) }
                        }
                    }
                }
                Text(WebCopy.notEncrypted)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: Space.s8 * 10)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s4)
            .frame(maxWidth: .infinity)
        }
    }

    private static let shown = 12
    private static let tiles = 4

    private func message(_ title: String, image: String, detail: String?) -> some View {
        EmptyCard(title, systemImage: image, detail: detail)
    }
}

/// Rows on one glass card, with a line between them.
struct WebRowCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Divider() }
            }
        }
        .padding(.horizontal, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
    }
}

/// One place to go: an icon, its name, a line or two about it, and a chevron.
struct WebLinkRow: View {
    let systemImage: String?
    /// A site's own color, for its icon on a colored square.
    var color: Color?
    let title: String
    var detail: String?
    var about: String?
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            HStack(spacing: Space.s3) {
                if let systemImage, let color {
                    TileIconSquare(systemImage, color: color, size: Space.s7)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedIcon()
                        .frame(width: Space.s6)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(2)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                    if let about, !about.isEmpty {
                        Text(about)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(3)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A tab as a picture of its page with its name under it.
struct WebTabTile: View {
    /// One column at the largest sizes, so names show whole.
    static func columns(for typeSize: DynamicTypeSize) -> [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: Space.s4), GridItem(.flexible())]
    }

    let tab: WebTab
    var isCurrent = false
    var onClose: (() -> Void)?
    let action: () -> Void

    @Environment(\.displayScale) private var scale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(theme.surfaceSunken.color)
                    .frame(height: Space.s8 * 2)
                    .overlay {
                        if let preview = tab.preview {
                            DownsampledImage(data: preview, maxPixels: Space.s8 * 4 * scale)
                        } else if !tab.isPrivate, let url = tab.page?.url ?? tab.address {
                            SceneArt(WebSiteArt.scene(of: url))
                        } else {
                            Image(systemName: tab.isPrivate ? "eye.slash" : "globe")
                                .font(Typeface.title)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .clipped()
                    .accessibilityHidden(true)
                Text(tab.title)
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .padding(Space.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(tab.isPrivate ? "Private tab, \(tab.title)" : tab.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if let onClose {
                HeaderButton("Close \(tab.title)", systemImage: "xmark", action: onClose)
                    .padding(Space.s2)
            }
        }
    }
}
