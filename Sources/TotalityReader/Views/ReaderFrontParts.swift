import SwiftUI
import TotalityCore
import TotalityUI

/// The colored tile before a row, or a book's cover.
struct ReaderRowIcon: View {
    let item: ReaderItem
    var model: ReaderModel? = nil
    var isDrive = false

    private static let side: CGFloat = 40

    var body: some View {
        if item.kind == .file, item.mime == ReadableText.epubMime, let model {
            ReaderBookArt(id: item.id, title: nil, item: item, model: model)
                .frame(width: Self.side, height: Self.side + Space.s3)
        } else {
            TileIconSquare(Self.symbol(of: item), color: Self.color(of: item, isDrive: isDrive, in: Theme.current).color,
                           size: Self.side)
        }
    }

    static func symbol(of item: ReaderItem) -> String {
        if item.kind == .folder { return "folder" }
        let mime = item.mime ?? ""
        if mime.hasPrefix("image/") { return "photo.on.rectangle" }
        if mime.hasPrefix("video/") { return "film" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if isSheet(mime) { return "tablecells" }
        if item.kind == .note || item.mime == "application/pdf" { return "doc.text" }
        return item.systemImage
    }

    static func color(of item: ReaderItem, isDrive: Bool, in theme: Theme) -> ColorToken {
        if isDrive { return theme.blue }
        if item.kind == .journal { return theme.plum }
        if item.kind == .folder || item.kind == .note { return theme.gold }
        let mime = item.mime ?? ""
        if mime == "application/pdf" { return theme.clay }
        if mime.hasPrefix("image/") || mime.hasPrefix("video/") || mime.hasPrefix("audio/") { return theme.pine }
        if isSheet(mime) || item.isArticle { return theme.teal }
        if mime == ReadableText.wordMime { return theme.blue }
        return theme.gold
    }

    private static func isSheet(_ mime: String) -> Bool {
        mime.contains("spreadsheet") || mime.contains("ms-excel") || mime == "text/csv"
    }
}

/// Both cover styles get their size from the enclosing row. The saved Home image
/// is available synchronously, even before the vault opens.
struct ReaderCoverPicture<Picture: View, Fallback: View>: View {
    let item: ReaderItem?
    let model: ReaderModel?
    @ViewBuilder let picture: (CGImage) -> Picture
    @ViewBuilder let fallback: () -> Fallback
    @State private var thumbnail: CGImage?
    @State private var loadedKey: String?

    var body: some View {
        let key = item.flatMap { $0.isBook ? $0.coverBlurKey : nil }
        let saved = item.flatMap { model?.homeCover(for: .item($0)) }
        let image = (key == loadedKey ? thumbnail : nil) ?? saved
        let blur = key == loadedKey || image != nil ? nil : key.flatMap { BlurShelf.shared.code(for: $0) }
        FadingPicture(image, blur: blur, picture: picture, placeholder: fallback)
            .task(id: key) {
                guard let key, let model, let item else { return }
                let found = await CoverThumbnails.shared.image(for: item, in: model.vault) { [weak model] in
                    await model?.drive?.keptCopy(forShelf: item.id)
                }
                guard !Task.isCancelled, !model.closed else { return }
                thumbnail = found
                loadedKey = key
                if let cover = found ?? saved { item.keepCoverBlur(cover) }
            }
    }
}

extension ReaderItem {
    var coverBlurKey: String { "reader-cover-\(id)-\(updatedAt.timeIntervalSinceReferenceDate.bitPattern)" }

    func keepCoverBlur(_ image: CGImage, on shelf: BlurShelf = .shared) {
        guard isBook, shelf.code(for: coverBlurKey) == nil, let code = BlurCode.make(image) else { return }
        shelf.keep(code, for: coverBlurKey)
    }
}

/// A book's own cover, or a drawn one. `title` is written on a drawn cover big enough to read it.
struct ReaderBookArt: View {
    let id: UUID
    let title: String?
    let item: ReaderItem?
    let model: ReaderModel

    private var scene: String {
        #if DEBUG
        if let override = DebugSampleAssets.sceneOverride(for: id.uuidString) { return override }
        #endif
        return SceneArt.scene(for: id.uuidString)
    }

    var body: some View {
        Color.clear
            .overlay { art }
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityHidden(true)
    }

    private var art: some View {
        ReaderCoverPicture(item: item, model: model) { thumbnail in
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .scaledToFill()
        } fallback: {
            ZStack(alignment: .leading) {
                SceneArt(scene)
                if let title {
                    // Dawn skies are pale, so their titles are dark; every other scene takes white.
                    Text(title)
                        .font(Typeface.reading(scale: 0.85))
                        .foregroundStyle((scene.hasPrefix("dawn") || scene.hasPrefix("storm") || scene.hasPrefix("pine1")
                                          ? Theme.light.textPrimary : Theme.light.accentOn).color)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .padding(Space.s3)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
        }
    }
}

extension ReaderModel {
    /// Stands for the journal's row among the sample's lines.
    static let sampleJournalID = UUID(uuidString: "00000000-0000-0000-0000-000000000106")!

    /// Only the sample screens ever have one.
    func sampleDetail(of id: UUID) -> String? {
        #if DEBUG
        return sampleDetails[id]
        #else
        return nil
        #endif
    }

    func isSampleDrive(_ id: UUID) -> Bool {
        #if DEBUG
        return sampleDriveIDs.contains(id)
        #else
        return false
        #endif
    }

    /// The books opened last, here or from Google Drive, for the covers above the front page's list.
    var coverShelf: [ShelfEntry] {
        let own = library.items.compactMap { item -> (entry: ShelfEntry, at: Date)? in
            guard item.isBook, let opened = library.openingDate(of: item) else { return nil }
            return (.item(item), opened)
        }
        let drive = (self.drive?.recent ?? [])
            .filter { $0.mime == "application/pdf" || $0.mime == ReadableText.epubMime }
            .map { recent in
                (entry: ShelfEntry.drive(recent, needsConnecting: self.drive?.needsConnecting(recent.account) ?? false),
                 at: recent.openedAt)
            }
        return (own + drive)
            .sorted { $0.at == $1.at ? $0.entry.id.uuidString < $1.entry.id.uuidString : $0.at > $1.at }
            .prefix(6)
            .map(\.entry)
    }

    /// How many files a folder holds, folders inside it included.
    func fileCount(in folder: ReaderItem) -> String {
        if let sample = sampleDetail(of: folder.id) { return sample }
        let count = library.descendants(of: folder.id).filter { $0.kind != .folder }.count
        return count == 1 ? "1 file" : "\(count) files"
    }

    /// The quiet line under a row. The front page says when; a folder says only what, unless it's in date order.
    func rowDetail(
        of item: ReaderItem, sortedBy sort: ReaderSort, onFront: Bool, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        if item.kind == .folder { return fileCount(in: item) }
        if let sample = sampleDetail(of: item.id) { return sample }
        if item.kind == .file, item.mime == ReadableText.epubMime { return "Book · offline" }
        let mime = item.mime ?? ""
        let media = ["image/": "Image", "video/": "Video", "audio/": "Audio"].first { mime.hasPrefix($0.key) }?.value
        let name = media ?? item.typeName
        let byDate = sort == .added || sort == .edited
        let saysWhen = byDate || (onFront && media == nil && mime != "application/pdf")
        guard saysWhen else { return name }
        let date = library.date(of: item, sortedBy: sort)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
        let when = days == 0 ? "today" : days == 1 ? "yesterday" : date.formatted(date: .abbreviated, time: .omitted)
        return "\(name) · \(when)"
    }

    /// Marks on a file, replies not counted.
    func markCount(of item: UUID) async -> Int {
        await marks(of: item).filter { $0.mark.parent == nil }.count
    }
}

extension View {
    func readerFrontRow(divider: Bool) -> some View {
        frame(minHeight: Space.s7)
            .overlay(alignment: .bottom) {
                if divider { RowLine().offset(y: Space.s1 + Space.s1 / 2) }
            }
    }
}
