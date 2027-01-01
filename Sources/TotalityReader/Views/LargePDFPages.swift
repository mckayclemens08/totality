import PDFKit
import SwiftUI
import TotalityUI

/// A PDF too big to hold whole, page after page (issue 124). Each page is drawn by CoreGraphics when it
/// comes near the screen and let go when it leaves, so a 1 GB scan never sits in memory. Read along marks
/// the words from that one page's text, as PDFKit finds them.
struct LargePDFPages: View {
    private static let coordinateSpaceName = "largePDFScroll"

    let pdf: LargePDF
    var marks: [ReaderMarks.Version] = []
    let follow: PDFFollow?
    let startPage: Int?
    let onPage: (Int) -> Void
    var session: MarkingSession?
    /// The mark chosen on the marks page.
    var goTo: ReaderMarks.Version?

    /// While a tool drags, one finger marks and two scroll.
    private var drags: Bool {
        session?.isMarking == true && [MarkTool.highlight, .draw, .erase].contains(session?.tool)
    }

    @State private var started = false
    @State private var pendingStartPage: Int?
    @State private var currentVisiblePage: Int?
    @State private var visibleFrames: [Int: CGRect] = [:]
    @State private var wasFollowing = false

    private struct FollowTarget: Equatable {
        let sentence: Int?
        let isFollowing: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: Space.s3) {
                        ForEach(0..<pdf.pageCount, id: \.self) { index in
                            LargePDFPage(
                                pdf: pdf, index: index, width: geometry.size.width, follow: follow, kept: marks,
                                session: session, drags: drags)
                                .id(index)
                                .background(
                                    GeometryReader { pageGeometry in
                                        Color.clear.preference(
                                            key: VisiblePDFPageFramesKey.self,
                                            value: [index: pageGeometry.frame(in: .named(Self.coordinateSpaceName))]
                                        )
                                    }
                                )
                        }
                    }
                    .padding(.vertical, Space.s3)
                    .background(ScrollWatcher { follow?.onScroll() })
                    #if canImport(UIKit)
                    .background(ScrollFingers(fingers: drags ? 2 : 1))
                    #endif
                }
                .coordinateSpace(name: Self.coordinateSpaceName)
                .onPreferenceChange(VisiblePDFPageFramesKey.self) { frames in
                    visibleFrames = frames
                    updateVisiblePage(from: frames, viewportHeight: geometry.size.height)
                }
                .onAppear {
                    guard !started else { return }
                    started = true
                    pendingStartPage = startPage
                    if let startPage {
                        currentVisiblePage = startPage
                        proxy.scrollTo(startPage, anchor: .top)
                    }
                }
                .onChange(of: goTo?.revision) {
                    if let page = goTo?.mark.spots.first?.page { withMotion(Motion.smooth) { proxy.scrollTo(page, anchor: .top) } }
                }
                .task(id: FollowTarget(sentence: follow?.highlight?.sentence, isFollowing: follow?.isFollowing ?? false)) {
                    scrollToFollow(with: proxy, viewportHeight: geometry.size.height, width: geometry.size.width)
                }
            }
        }
    }

    private func updateVisiblePage(from frames: [Int: CGRect], viewportHeight: CGFloat) {
        guard started, viewportHeight > 0 else { return }
        if let pending = pendingStartPage {
            // A short final page can be on screen without having the most visible area.
            guard let target = frames[pending], target.maxY > 0, target.minY < viewportHeight else { return }
            pendingStartPage = nil
            return
        }
        let mapped = frames.map { (index: $0.key, minY: $0.value.minY, maxY: $0.value.maxY) }
        guard let page = LargePDF.visiblePage(
            frames: mapped, viewportHeight: viewportHeight, lastPage: pdf.pageCount - 1
        ) else { return }
        guard page != currentVisiblePage else { return }
        currentVisiblePage = page
        onPage(page)
    }

    private func scrollToFollow(with proxy: ScrollViewProxy, viewportHeight: CGFloat, width: CGFloat) {
        let isFollowing = follow?.isFollowing ?? false
        let justToggledOn = isFollowing && !wasFollowing
        wasFollowing = isFollowing
        guard let follow, isFollowing, let highlight = follow.highlight,
              let piece = follow.map.pieces(of: highlight.range).first
        else { return }

        if !justToggledOn, isPieceVisible(piece, viewportHeight: viewportHeight, width: width) {
            return
        }
        let anchor = followAnchor(for: piece.page, range: piece.range, width: width)
        withMotion(Motion.smooth) { proxy.scrollTo(piece.page, anchor: anchor) }
    }

    private func isPieceVisible(_ piece: (page: Int, range: NSRange), viewportHeight: CGFloat, width: CGFloat) -> Bool {
        guard viewportHeight > 0, let frame = visibleFrames[piece.page] else { return false }
        if let rect = sentenceRect(on: piece.page, range: piece.range, width: width) {
            let minY = frame.minY + rect.minY
            let maxY = frame.minY + rect.maxY
            return minY >= 0 && maxY <= viewportHeight
        }
        return frame.minY >= 0 && frame.maxY <= viewportHeight
    }

    private func followAnchor(for page: Int, range: NSRange, width: CGFloat) -> UnitPoint {
        guard width > 0, let rect = sentenceRect(on: page, range: range, width: width) else { return .center }
        let size = pdf.size(of: page)
        let pageHeight = width * size.height / max(1, size.width)
        guard pageHeight > 0 else { return .center }
        let y = min(max(rect.midY / pageHeight, 0), 1)
        return UnitPoint(x: 0.5, y: y)
    }

    private func sentenceRect(on page: Int, range: NSRange, width: CGFloat) -> CGRect? {
        guard let text = pdf.textPage(page),
              let selection = text.page.selection(for: range)
        else { return nil }
        return pdf.viewRect(selection.bounds(for: text.page), page: page, width: width)
    }
}

private struct VisiblePDFPageFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// One page of a large PDF, drawn for its width, with any read-along marks over it.
private struct LargePDFPage: View {
    let pdf: LargePDF
    let index: Int
    let width: CGFloat
    let follow: PDFFollow?
    let kept: [ReaderMarks.Version]
    var session: MarkingSession?
    var drags = false

    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL

    private var height: CGFloat {
        let size = pdf.size(of: index)
        return width * size.height / size.width
    }

    var body: some View {
        let theme = Theme.current
        ZStack(alignment: .topLeading) {
            if let image {
                Image(decorative: image, scale: displayScale)
                    .resizable()
                    .interpolation(.high)
            } else {
                Rectangle().fill(theme.surface.color)
            }
            highlights(ownMarks.fills + marks)
            ownWriting(ownMarks)
        }
        .frame(width: width, height: height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in tapped(at: point) }
        .overlay {
            if drags, let session {
                PageTouches(
                    color: session.tool == .draw ? PDFMarks.ink(session.color) : nil,
                    lineWidth: session.width * width / max(1, pdf.size(of: index).width),
                    onDrag: dragged, onTap: tapped)
            }
        }
        .accessibilityLabel("Page \(index + 1)")
        .task(id: width) {
            let pixels = Int(width * displayScale)
            let pdf = pdf
            let index = index
            image = await Task.detached(priority: .userInitiated) { pdf.image(of: index, pixelWidth: pixels) }.value
        }
        // A page off screen lets go of its picture, so a long scroll doesn't add up.
        .onDisappear { image = nil }
    }

    private typealias Mark = LargePageMarks.Fill

    private var ownMarks: LargePageMarks {
        guard kept.contains(where: { $0.mark.spots.contains { $0.page == index } }) else { return LargePageMarks() }
        return LargePageMarks(kept, page: index, to: pdf.viewTransform(page: index, width: width))
    }

    private func highlights(_ fills: [Mark]) -> some View {
        ForEach(Array(fills.enumerated()), id: \.offset) { _, mark in
            Rectangle()
                .fill(mark.color)
                .frame(width: mark.rect.width, height: mark.rect.height)
                .offset(x: mark.rect.minX, y: mark.rect.minY)
                // Over the page like a highlighter, so the words still show through.
                .blendMode(.multiply)
                .allowsHitTesting(false)
        }
    }

    /// Drawings, typed words and the sign that words have a note.
    @ViewBuilder private func ownWriting(_ own: LargePageMarks) -> some View {
        ForEach(Array(own.lines.enumerated()), id: \.offset) { _, line in
            Path { $0.addLines(line.points) }
                .stroke(line.color, style: StrokeStyle(lineWidth: line.width, lineCap: .round, lineJoin: .round))
                .allowsHitTesting(false)
        }
        ForEach(Array(own.words.enumerated()), id: \.offset) { _, words in
            Text(words.text)
                // The page's own lettering, as PDFMarks writes it into a PDF, not the app's type.
                .font(Font(CTFontCreateUIFontForLanguage(.system, words.size, nil)!))
                .foregroundStyle(words.color)
                .frame(width: words.rect.width, height: words.rect.height, alignment: .topLeading)
                .offset(x: words.rect.minX, y: words.rect.minY)
                .allowsHitTesting(false)
        }
        ForEach(Array(own.notes.enumerated()), id: \.offset) { _, note in
            Image(systemName: "note.text")
                .foregroundStyle(note.color)
                .offset(x: note.rect.maxX, y: note.rect.minY)
                .accessibilityLabel("Note")
                .allowsHitTesting(false)
        }
    }

    /// A finger dragged across the page, in the page's own points.
    private func dragged(_ points: [CGPoint]) {
        guard let session else { return }
        let onPage = points.compactMap { pdf.pagePoint($0, page: index, width: width) }
        let text = session.tool == .highlight ? pdf.textPage(index) : nil
        Task {
            await session.dragged(onPage, page: index, words: text?.page)
            // The page's copy lives as long as its document.
            withExtendedLifetime(text) {}
        }
    }

    /// The sentence being read, and its word, wherever they fall on this page.
    private var marks: [Mark] {
        guard let follow, let highlight = follow.highlight else { return [] }
        let palette = pdfHighlightTheme
        let sentence = rects(follow.map, highlight.range).map { Mark(rect: $0, color: palette.highlight.color) }
        let word = highlight.word.map { rects(follow.map, $0).map { Mark(rect: $0, color: palette.highlightStrong.color) } } ?? []
        return sentence + word
    }

    private func rects(_ map: PDFPageMap, _ range: Range<Int>) -> [CGRect] {
        let here = map.pieces(of: range).filter { $0.page == index }
        guard !here.isEmpty, let text = pdf.textPage(index) else { return [] }
        let page = text.page
        return here.flatMap { piece -> [CGRect] in
            guard let selection = page.selection(for: piece.range) else { return [] }
            return selection.selectionsByLine().map { pdf.viewRect($0.bounds(for: page), page: index, width: width) }
        }
    }

    /// A link opens, once it passes the same check as a doc's. A tap on words starts Listen there.
    private func tapped(at point: CGPoint) {
        guard let onPage = pdf.pagePoint(point, page: index, width: width) else { return }
        if let link = pdf.links(on: index).first(where: { $0.rect.contains(onPage) }) {
            if DocText.isOpenable(link.url) { openURL(link.url) }
            return
        }
        if session?.tapped(onPage, page: index) == true { return }
        guard let follow, let text = pdf.textPage(index) else { return }
        let page = text.page
        let character = page.characterIndex(at: onPage)
        guard character != NSNotFound, let offset = follow.map.offset(page: index, character: character) else { return }
        follow.onTap(offset)
    }
}

/// One person's marks on a large page, placed on the page as it's shown.
struct LargePageMarks {
    struct Fill {
        let rect: CGRect
        let color: Color
    }
    struct Line {
        let points: [CGPoint]
        let width: CGFloat
        let color: Color
    }
    struct Words {
        let text: String
        let rect: CGRect
        let size: CGFloat
        let color: Color
    }

    var fills: [Fill] = []
    var lines: [Line] = []
    var words: [Words] = []
    var notes: [Fill] = []

    init() {}

    @MainActor
    init(_ marks: [ReaderMarks.Version], page: Int, to view: CGAffineTransform) {
        let scale = hypot(view.a, view.b)
        // Replies show nothing of their own.
        for mark in marks.map(\.mark) where mark.parent == nil {
            for spot in mark.spots where spot.page == page {
                let rects = spot.rects.map { $0.rect.applying(view) }
                let color = PDFMarks.token(mark.color, kind: mark.kind).color
                switch mark.kind {
                case .highlight: fills += rects.map { Fill(rect: $0, color: color) }
                case .underline:
                    fills += rects.map { Fill(rect: CGRect(x: $0.minX, y: $0.maxY - 2, width: $0.width, height: 2), color: color) }
                case .comment:
                    fills += rects.map { Fill(rect: $0, color: color) }
                    if let first = rects.first { notes.append(Fill(rect: first, color: PDFMarks.ink(mark.color).color)) }
                case .text:
                    if let first = rects.first {
                        words.append(Words(text: mark.body ?? "", rect: first, size: 14 * scale, color: PDFMarks.ink(mark.color).color))
                    }
                case .ink:
                    if let stroke = mark.stroke {
                        lines.append(Line(
                            points: stroke.points.map { $0.applying(view) }, width: stroke.width * scale,
                            color: PDFMarks.ink(mark.color).color))
                    }
                }
            }
        }
    }
}

#if canImport(UIKit)
/// One finger on a page while a tool is out: a drag draws, erases or runs over words, and a tap is a tap.
private struct PageTouches: UIViewRepresentable {
    let color: ColorToken?
    let lineWidth: CGFloat
    let onDrag: ([CGPoint]) -> Void
    let onTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> Touches { Touches() }

    func updateUIView(_ view: Touches, context: Context) {
        view.line.strokeColor = color?.platformColor.cgColor
        view.line.lineWidth = lineWidth
        view.onDrag = onDrag
        view.onTap = onTap
    }

    final class Touches: UIView {
        let line = CAShapeLayer()
        var onDrag: ([CGPoint]) -> Void = { _ in }
        var onTap: (CGPoint) -> Void = { _ in }
        private var points: [CGPoint] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            line.fillColor = nil
            line.lineCap = .round
            line.lineJoin = .round
            layer.addSublayer(line)
            let pen = UIPanGestureRecognizer(target: self, action: #selector(moved))
            pen.maximumNumberOfTouches = 1
            addGestureRecognizer(pen)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }

        required init?(coder: NSCoder) { nil }

        @objc private func moved(_ pen: UIPanGestureRecognizer) {
            switch pen.state {
            case .began, .changed:
                points.append(pen.location(in: self))
                let path = CGMutablePath()
                path.addLines(between: points)
                line.path = path
            case .ended:
                onDrag(points)
                points = []
                line.path = nil
            default:
                points = []
                line.path = nil
            }
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) { onTap(tap.location(in: self)) }
    }
}

/// How many fingers scroll the pages.
private struct ScrollFingers: UIViewRepresentable {
    let fingers: Int

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let fingers = fingers
        // It has no superview yet on the first pass.
        Task { @MainActor [weak view] in
            var parent = view?.superview
            while let current = parent, !(current is UIScrollView) { parent = current.superview }
            (parent as? UIScrollView)?.panGestureRecognizer.minimumNumberOfTouches = fingers
        }
    }
}
#else
private struct PageTouches: View {
    let color: ColorToken?
    let lineWidth: CGFloat
    let onDrag: ([CGPoint]) -> Void
    let onTap: (CGPoint) -> Void

    @State private var points: [CGPoint] = []

    var body: some View {
        ZStack {
            if let color { Path { $0.addLines(points) }.stroke(color.color, lineWidth: lineWidth) }
            Color.clear.contentShape(Rectangle())
        }
        .onTapGesture(coordinateSpace: .local) { onTap($0) }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .local)
            .onChanged { points.append($0.location) }
            .onEnded { _ in
                onDrag(points)
                points = []
            })
    }
}
#endif
