import SwiftUI
import TotalityCore
import TotalityUI

/// The Reader's home tile at each size, on the soft accent (redesign, 2026-11-17). Small is the front
/// item and a Listen button. Medium is what's being heard, where you are, and play or pause beside a
/// bar of how far along it is. Large adds the item's mark and, under it, the rest of the shelf as far
/// as fits. Linked Google Drive folders and files sit in the same list, by when they were last opened.
public struct ReaderHomeTile: View {
    private let model: ReaderModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    /// `onOpen` brings the Reader up after an item has been asked for.
    public init(model: ReaderModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    func open(_ entry: ShelfEntry) {
        model.requestedItem = entry.id
        onOpen()
    }

    private var header: String {
        model.homeIsListening ? "Listening · Reader" : "Reader"
    }

    /// Where you are, or empty (never the file type — Closing 9 / 14).
    private func detail(_ entry: ShelfEntry) -> String {
        Self.detailText(entryID: entry.id, homePlaceID: model.homePlaceID, homePlace: model.homePlace)
    }

    static func detailText(entryID: UUID, homePlaceID: UUID?, homePlace: String?) -> String {
        guard homePlaceID == entryID, let homePlace, !homePlace.isEmpty else { return "" }
        return homePlace
    }

    public var body: some View {
        Group {
            switch size {
            case .small: small.tilePadding()
            case .medium: medium.tilePadding()
            case .large: hero
            }
        }
        .task(id: model.frontOfShelf?.id) {
            await model.loadHomePlace()
        }
    }

    // MARK: Small

    private var small: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            TileHeader(model.homeIsListening ? "Listening" : "Reader", systemImage: "book", isTinted: model.homeIsListening)
            if let front = model.frontOfShelf {
                HStack(alignment: .top, spacing: Metric.tileItemGap) {
                    ShelfMark(entry: front, model: model, width: Space.s7 - Space.s1)
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text(front.title)
                            .font(Typeface.caption.weight(.bold))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(3)
                        Text(detail(front))
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
                .tileLink(front.title) { open(front) }
                Spacer(minLength: 0)
                if model.homeOffersListen {
                    ReaderTileListen(model: model, diameter: Space.s6, showsLabel: true, onOpen: onOpen)
                        .tileControl()
                }
            } else {
                empty
            }
        }
    }

    // MARK: Medium

    private var medium: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader(header, systemImage: "book", isTinted: model.homeIsListening)
            if let front = model.frontOfShelf {
                VStack(alignment: .leading, spacing: 0) {
                    Text(front.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(detail(front))
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                .padding(.top, Space.s1)
                .tileLink(front.title) { open(front) }
                Spacer(minLength: 0)
                listenRow(diameter: Space.s6 + Space.s1 + Space.s1 / 2)
            } else {
                empty
            }
        }
    }

    // MARK: Large hero (approved mockup, 2026-12-26: 224pt, full-bleed darkened cover/scene, 126x184 cover, white Listen pill)

    private var hero: some View {
        Group {
            if let front = model.frontOfShelf {
                ReaderHeroContent(entry: front, model: model, detail: detail(front)) { open(front) }
            } else {
                empty.tilePadding()
            }
        }
    }

    @ViewBuilder private func listenRow(diameter: CGFloat) -> some View {
        if model.homeOffersListen {
            HStack(spacing: Space.s2) {
                ReaderTileListen(model: model, diameter: diameter, showsLabel: !model.homeIsListening, onOpen: onOpen)
                    .tileControl()
                if model.homeIsListening {
                    ListenBars(progress: model.listen.progress)
                }
            }
        }
    }

    private var empty: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Spacer(minLength: 0)
            Text("Nothing here yet")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            TileCalm("Add a file, a note or a Drive folder.")
        }
    }
}

/// The full-bleed hero card for Reader on Home (approved mockup, 2026-12-26).
private struct ReaderHeroContent: View {
    let entry: ShelfEntry
    let model: ReaderModel
    let detail: String
    let onOpen: @MainActor () -> Void

    @State private var thumbnail: CGImage?
    @State private var loadedItem: ReaderItem?

    private var coverSceneName: String {
        #if DEBUG
        if let override = DebugSampleAssets.readerCoverScene { return override }
        #endif
        return SceneArt.scene(for: entry.id.uuidString)
    }

    private var backdropSceneName: String {
        #if DEBUG
        if let override = DebugSampleAssets.readerHeroBackground { return override }
        #endif
        return coverSceneName
    }

    private var progress: Double {
        let listenProgress = model.listen.progress
        if model.homeIsListening, listenProgress > 0 { return min(listenProgress, 1) }
        guard model.homePlaceID == entry.id else { return 0 }
        return model.homeReadingFraction ?? 0
    }

    var body: some View {
        let blur = loadedItem == entry.coverItem ? nil : entry.coverItem.flatMap { BlurShelf.shared.code(for: $0.coverBlurKey) }
        let realCover = model.homeCover(for: entry) ?? (loadedItem == entry.coverItem ? thumbnail : nil)
        let playing = model.homeIsListening && !model.listen.isPaused
        ZStack {
            FadingPicture(realCover, blur: blur) { realCover in
                Image(decorative: realCover, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 24)
                    .clipped()
            } placeholder: {
                SceneArt(backdropSceneName)
            }
            LinearGradient(
                colors: [
                    Color(red: 10/255, green: 24/255, blue: 24/255, opacity: 0.62),
                    Color(red: 10/255, green: 24/255, blue: 24/255, opacity: 0.82),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            HStack(alignment: .top, spacing: 18) {
                coverArt(realCover, blur: blur)
                    .frame(width: 126, height: 184)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 6)
                    .tileLink(entry.title) {
                        onOpen()
                    }
                VStack(alignment: .leading, spacing: 0) {
                    TileHeader("Reader", systemImage: "book", onPhoto: true)
                    Text(entry.title)
                        .font(.custom("Geist Serif", size: 30, relativeTo: .title))
                        .lineSpacing(-2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.custom("Geist", size: 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if progress > 0 {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(Color.white.opacity(0.3))
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: max(4, proxy.size.width * progress))
                                }
                        }
                        .frame(height: 4)
                        .padding(.bottom, 14)
                    }
                    if model.homeOffersListen {
                        Button {
                            if playing {
                                model.listen.togglePause()
                            } else if model.homeCanListen {
                                Task { await model.playFromHome() }
                            } else {
                                model.listenWhenOpened = true
                                onOpen()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: playing ? "pause.fill" : "play.fill")
                                    .font(Typeface.caption.weight(.semibold))
                                Text(playing ? "Pause" : "Listen")
                                    .font(.custom("Geist", size: 15, relativeTo: .callout).weight(.semibold))
                            }
                            .foregroundStyle(Color(red: 17/255, green: 17/255, blue: 17/255))
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .background(Color.white, in: Capsule())
                            .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityLabel(playing ? "Pause" : "Listen")
                        .tileControl()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tileLink(entry.title) {
                    onOpen()
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: entry.coverItem) {
            #if DEBUG
            if model.isHomeSample { return }
            #endif
            guard let item = entry.coverItem, item.isBook, !model.closed else { return }
            if let saved = model.homeCover(for: entry) {
                item.keepCoverBlur(saved)
                return
            }
            let image = await CoverThumbnails.shared.image(for: item, in: model.vault) { [weak model] in
                await model?.drive?.keptCopy(forShelf: item.id)
            }
            guard !Task.isCancelled, !model.closed else { return }
            thumbnail = image
            loadedItem = item
            if let image {
                item.keepCoverBlur(image)
                await model.rememberHomeCover(image, for: item)
            }
        }
    }

    @ViewBuilder private func coverArt(_ realCover: CGImage?, blur: Data?) -> some View {
        FadingPicture(realCover, blur: blur) { realCover in
            Image(decorative: realCover, scale: 1)
                .resizable()
                .scaledToFill()
        } placeholder: {
            ZStack(alignment: .topLeading) {
                SceneArt(coverSceneName)
                let isLightTop = coverSceneName.hasPrefix("dawn")
                Text(entry.title)
                    .font(.custom("Geist Serif", size: 19, relativeTo: .headline))
                    .foregroundStyle(isLightTop ? Color(red: 61/255, green: 44/255, blue: 58/255) : .white)
                    .shadow(color: isLightTop ? .clear : Color.black.opacity(0.35), radius: 4, x: 0, y: 1)
                    .padding(10)
                    .multilineTextAlignment(.leading)
            }
        }
    }

}

/// The cover or fallback mark at a size that fits the home tile.
private struct ShelfMark: View {
    let entry: ShelfEntry
    let model: ReaderModel
    let width: CGFloat

    var body: some View {
        ReaderCover(systemImage: entry.systemImage, isAccent: true, width: width, height: width * 4 / 3,
                    toneID: entry.id, item: entry.coverItem, model: model)
    }
}

/// How far along Listen is, as a row of bars: the heard part in the accent, the rest fainter.
private struct ListenBars: View {
    let progress: Double

    /// Bar heights in quarters of `Space.s1`, a fixed shape so the row reads as sound, not data.
    private static let heights: [CGFloat] = [6, 12, 18, 10, 22, 14, 8, 20, 16, 24, 12, 6, 18, 24, 12, 8, 14, 20, 10, 16]
    private static let unheard = 0.4

    var body: some View {
        let theme = Theme.current
        let heard = Int((min(max(progress, 0), 1) * Double(Self.heights.count)).rounded())
        HStack(spacing: Space.s1 - Space.hairline) {
            ForEach(Array(Self.heights.enumerated()), id: \.offset) { index, height in
                Capsule()
                    .fill(theme.accent.color)
                    .opacity(index < heard ? 1 : Self.unheard)
                    .frame(width: Space.s1 - Space.hairline, height: height * Space.s1 / 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Listen progress")
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }
}

/// Play or pause, working on the tile. Something that has to open first, like a Drive file, opens in
/// the Reader and starts there.
private struct ReaderTileListen: View {
    let model: ReaderModel
    let diameter: CGFloat
    let showsLabel: Bool
    let onOpen: @MainActor () -> Void

    var body: some View {
        let theme = Theme.current
        let playing = model.homeIsListening && !model.listen.isPaused
        Button {
            if playing {
                model.listen.togglePause()
            } else if model.homeCanListen {
                Task { await model.playFromHome() }
            } else if let front = model.frontOfShelf {
                model.listenWhenOpened = true
                model.requestedItem = front.id
                onOpen()
            }
        } label: {
            HStack(spacing: Space.s2) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(Typeface.caption.weight(.bold))
                    .foregroundStyle(theme.accentOn.color)
                    .fixedIcon()
                    .frame(width: diameter, height: diameter)
                    .background(Circle().fill(theme.accent.color))
                if showsLabel {
                    Text("Listen")
                        .font(Typeface.tileLabel)
                        .foregroundStyle(theme.accent.color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(playing ? "Pause" : "Listen")
    }
}
