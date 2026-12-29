import SwiftUI
import TotalityUI

/// Photos' home tile, full bleed (redesign, 2026-11-17). Small is the newest photo edge to edge. Medium
/// is the newest large on the left with two more stacked beside it. Large is the newest across the top
/// with three more under it. Each opens in the viewer. The thumbnails are opened on this device the same
/// way the library opens them, so the server sees nothing it wouldn't see when Photos opens. Recently
/// Deleted never shows here.
public struct PhotosHomeTile: View {
    @State private var previewTakingLonger = false
    private let model: PhotosModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    /// `onOpen` brings Photos up after a photo has been asked for.
    public init(model: PhotosModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .ready:
                let newest = model.newest(4)
                if !newest.isEmpty {
                    wall(newest)
                } else if model.isOffline {
                    status(title: "Photos unavailable offline", loading: false)
                } else {
                    front
                }
            case .loading:
                let newest = model.newest(4)
                if newest.isEmpty {
                    status(
                        title: previewTakingLonger ? "Photos are taking longer" : "Opening your photos",
                        loading: !previewTakingLonger
                    )
                } else {
                    wall(newest)
                }
            case .unavailable:
                // Opening Photos says why, as the home page's other modules do.
                TileQuiet("Photos", line: "Open to see your photos").tilePadding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: ObjectIdentifier(model)) { await model.loadHomePreview() }
        .task(id: ObjectIdentifier(model)) {
            previewTakingLonger = false
            guard model.phase == .loading else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if !Task.isCancelled, model.phase == .loading {
                previewTakingLonger = true
            }
        }
    }

    @ViewBuilder private func wall(_ items: [PhotoItem]) -> some View {
        let lead = items[0]
        let rest = Array(items.dropFirst())
        switch size {
        case .small:
            // Approved mockup (2026-12-26): "Photos" label + 2×2 grid of rounded-10 thumbnails.
            VStack(alignment: .leading, spacing: 10) {
                TileHeader("Photos", systemImage: "photo.on.rectangle")
                if items.count >= 2 {
                    let gridItems = Array(items.prefix(4))
                    let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(Array(gridItems.enumerated()), id: \.element.id) { index, item in
                            gridThumb(item, index: index)
                                .frame(height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .tileLink(PhotoCell.label(of: item)) {
                                    model.requestedItem = item.id
                                    onOpen()
                                }
                        }
                    }
                } else {
                    photo(lead, caption: true, corner: 12)
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        case .medium:
            HStack(spacing: Metric.tileBleed) {
                photo(lead, caption: true)
                if !rest.isEmpty {
                    VStack(spacing: Metric.tileBleed) {
                        ForEach(rest.prefix(2)) { photo($0) }
                    }
                }
            }
            .padding(Metric.tileBleed)
        case .large:
            // The newest takes three fifths of the height, and the rest share the strip under it.
            GeometryReader { proxy in
                VStack(spacing: Metric.tileBleed) {
                    photo(lead, caption: true)
                        .frame(height: rest.isEmpty ? proxy.size.height : proxy.size.height * 3 / 5)
                    if !rest.isEmpty {
                        HStack(spacing: Metric.tileBleed) {
                            ForEach(rest.prefix(3)) { photo($0) }
                        }
                    }
                }
            }
            .padding(Metric.tileBleed)
        }
    }

    @ViewBuilder private func gridThumb(_ item: PhotoItem, index: Int) -> some View {
        #if DEBUG
        if DebugSampleAssets.isSample, index < DebugSampleAssets.photoScenes.count {
            SceneArt(DebugSampleAssets.photoScenes[index])
        } else {
            PhotoCell(model: model, item: item, fills: true)
        }
        #else
        PhotoCell(model: model, item: item, fills: true)
        #endif
    }

    private func photo(_ item: PhotoItem, caption: Bool = false, corner: CGFloat = Radius.tile - Metric.tileBleed) -> some View {
        PhotoCell(model: model, item: item, fills: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if caption { PhotoCaption(text: Self.caption(of: item)) }
            }
            .tileLink(PhotoCell.label(of: item)) {
                model.requestedItem = item.id
                onOpen()
            }
    }

    /// The photo's own caption, or the day it's from.
    static func caption(of item: PhotoItem, now: Date = Date()) -> String {
        if let caption = item.details.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            return caption
        }
        let calendar = Calendar.current
        if calendar.isDateInToday(item.date) { return "Today" }
        if calendar.isDateInYesterday(item.date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: item.date, to: now).day, days < 7 {
            return item.date.formatted(.dateTime.weekday(.wide))
        }
        return item.date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// While the library opens, the tile says so. No photo shows until the library is ready, so nothing
    /// of another account's can linger here.
    private func status(title: String, loading: Bool) -> some View {
        let theme = Theme.current
        return VStack(spacing: Space.s2) {
            if loading { ProgressView().accessibilityHidden(true) }
            Text(title)
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .tilePadding()
    }

    /// With nothing added yet, the tile says what it's for.
    private var front: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader("Photos", systemImage: "photo.on.rectangle")
            Spacer(minLength: 0)
            Text("No photos yet")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Photos you add are sealed before they upload.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .tilePadding()
    }
}

/// A few words on a photo, on a dark wash so they read on any picture.
private struct PhotoCaption: View {
    private static let wash = 0.55

    let text: String

    var body: some View {
        let theme = Theme.current
        Text(text)
            .font(Typeface.micro.weight(.semibold))
            .foregroundStyle(theme.accentOn.color)
            .lineLimit(1)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1 / 2 + Space.hairline)
            .background(theme.textPrimary.color.opacity(Self.wash), in: RoundedRectangle(cornerRadius: Radius.sm / 1.25, style: .continuous))
            .padding(Space.s2)
            .accessibilityHidden(true)
    }
}
