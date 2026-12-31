#if DEBUG
import SwiftUI
import TotalityCore
import TotalityUI

/// Photography uses no speech, real account, imported file or position callback.
@MainActor private final class SilentBookVoice: SpeechEngine {
    var onFinish: (() -> Void)?
    var onWord: ((Int) -> Void)?
    var onStatus: ((String?) -> Void)?
    func speak(_ text: String, speed: Double) {}
    func pause() {}
    func resume() {}
    func stop() {}
}

struct BookSample: View {
    let route: String
    let model: ReaderModel
    @State private var sheet = false
    @State private var listen = BookSample.player()
    @State private var onWebsite = true
    private static let preferences: UserDefaults = {
        let defaults = UserDefaults(suiteName: "ReaderBookSample-\(UUID())")!
        defaults.register(defaults: [ReadingTypography.fontKey: 1.3, ReadingTypography.lineKey: 1.7,
                                     ReadingTypography.widthKey: 260.0, BookPage.plainTextKey: false,
                                     BookPage.scrollKey: false, ReadingTypography.faceKey: ReadingTypography.Face.serif.rawValue])
        return defaults
    }()
    private static let title = "The Living Mountain"
    private static let opening = "Wind came first, then light. "
    private static let sentence = "By the time the cloud lifted we could see the whole ridge."
    private static let id = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
    private static let titles = ["The plateau", "The recesses", "The group", "Water", "Frost and snow"]

    static func player() -> ListenController {
        let controller = ListenController(engine: SilentBookVoice())
        let news = ContentRef(module: .news, kind: .newsArticle, id: UUID(), keyRef: .plain,
                              preview: .init(title: "First big storm of the season"))
        let queue = [
            ListenTrack(id: UUID(), title: "Packing notes", text: String(repeating: "Tent and poles. ", count: 135)),
            ListenTrack(id: news.id, title: news.preview.title, text: String(repeating: "Snow on the pass. ", count: 350), source: news)
        ].compactMap { $0 }
        if let track = ListenTrack(id: id, title: title, text: opening + sentence, startOffset: opening.utf16.count) {
            controller.stageSample(track, waiting: queue, word: "By the time the ".utf16.count)
        }
        return controller
    }

    @ViewBuilder var body: some View {
        switch model.debugBookState {
        case "loading":
            ProgressView("Opening document").frame(maxWidth: .infinity, maxHeight: .infinity).background(Backdrop())
        case "failed":
            ReaderMessage(systemImage: "exclamationmark.triangle", title: "The pages didn't open",
                          detail: ReaderError.notReadable.message, retry: { model.debugBookState = "sample" })
                .background(Backdrop())
        case "empty":
            if route == "lqueue" {
                UpNextSheet(listen: ListenController(engine: SilentBookVoice()))
            } else {
                ReaderMessage(systemImage: "doc.text.magnifyingglass", title: "Nothing to read here",
                              detail: "This file has no words in it.").background(Backdrop())
            }
        default: content
        }
    }

    private var content: some View {
        Group {
            if ["book", "toc", "text", "m-book"].contains(route) { book }
            else { playerPage }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s4)
        .background(Backdrop())
        .overlay { if route.hasPrefix("m-") { menu } }
        .onAppear { sheet = ["toc", "text", "voices", "lqueue"].contains(route) }
        .sheet(isPresented: $sheet) {
            switch route {
            case "toc":
                BookContentsSheet(titles: Self.titles, current: 0, pages: [38, 52, 61, 70, 81]) { _ in }
            case "text":
                ReadingTypographySheet(isBook: true).defaultAppStorage(Self.preferences).allowsHitTesting(false)
            case "voices":
                VoiceChoices(voices: ["Ava", "Tom", "Serena"].map {
                    ListenVoiceOption(id: $0, name: $0, detail: "", isNatural: false, language: "en")
                }, selected: "Ava", headings: .constant(true), select: { _ in })
            default: UpNextSheet(listen: listen)
            }
        }
    }

    private var book: some View {
        VStack(spacing: Space.s4) {
            PageBar(onBack: { model.debugBookRoute = nil }) {
                PageBarTitle(Self.title, detail: "Chapter 2 · page \(onWebsite ? 41 : 52) of 114")
            } trailing: {
                HeaderButton("Marks", systemImage: "highlighter") {}
                HeaderButton("More", systemImage: "ellipsis") { model.debugBookRoute = "m-book" }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    Text("The plateau").font(Typeface.screenTitle)
                    Text(passage)
                        .font(Typeface.reading(scale: 1.13))
                        .lineSpacing(Space.s2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if onWebsite { PlaceOffer(page: 52, website: true) { onWebsite = false } }
            BookActions(count: 2, listen: { model.debugBookRoute = "listen" }, marks: {})
        }
        .padding(.vertical, Space.s3)
    }

    private var passage: AttributedString {
        var words = AttributedString(Self.opening + "By the time the cloud lifted we could see the whole ridge, and the lochan below it, still holding the night.\n\nWe walked on without speaking. There was nothing to add.\n\nLater, on the way down, the stones were warm and the burn was loud with melt.\n\nBy evening the snow had gone blue. We counted the lights coming on in the valley and did not hurry toward them.")
        if let range = words.range(of: "By the time the cloud lifted we could see the whole ridge") {
            words[range].backgroundColor = Theme.current.highlightYellow.color
        }
        if let range = words.range(of: "There was nothing to add.") { words[range].backgroundColor = Theme.current.highlightPink.color }
        return words
    }

    private var playerPage: some View {
        VStack(spacing: Space.s4) {
            PageBar(onBack: { model.debugBookRoute = "book" }) { EmptyView() } trailing: {
                HeaderButton("Up next", systemImage: "list.bullet") { model.debugBookRoute = "lqueue" }
            }
            ScrollView {
                ReaderBookArt(id: Self.id, title: Self.title, item: nil, model: model).frame(width: 150, height: 216)
                Text("The plateau").font(Typeface.title).padding(.top, Space.s4)
                ListenBar(listen: listen, timer: ListenSleepTimer(), isFull: true) {}
                    .allowsHitTesting(false)
            }
        }.padding(.top, Space.s2)
    }

    private var menu: some View {
        let rows: [(String, String)] = switch route {
        case "m-book": [("Contents", "list.bullet"), ("Text", "textformat"), ("Find", "magnifyingglass"),
                        ("Send or save", "square.and.arrow.up"), ("Ask about this", "sparkles"), ("Remind me", "clock")]
        case "m-speed": ListenController.speeds.map { (ListenBar.label(forSpeed: $0), $0 == 1.25 ? "checkmark" : "clock") }
        default: [("15 minutes", "moon"), ("30 minutes", "moon"), ("End of chapter", "moon")]
        }
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                if index > 0 { Divider() }
                HStack {
                    Text(rows[index].0)
                    Spacer()
                    Image(systemName: rows[index].1)
                }.frame(minHeight: Metric.headerButton).padding(.horizontal, Space.s4)
            }
        }
        .font(Typeface.body)
        .foregroundStyle(Theme.current.textPrimary.color)
        .frame(maxWidth: 262)
        .background(Theme.current.bg.color, in: RoundedRectangle(cornerRadius: Radius.lg))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, Space.s8)
    }
}
#endif
