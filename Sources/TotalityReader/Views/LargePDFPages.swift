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
                            LargePDFPage(pdf: pdf, index: index, width: geometry.size.width, follow: follow, kept: marks)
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
            ForEach(Array((ownMarks + marks).enumerated()), id: \.offset) { _, mark in
                Rectangle()
                    .fill(mark.color)
                    .frame(width: mark.rect.width, height: mark.rect.height)
                    .offset(x: mark.rect.minX, y: mark.rect.minY)
                    // Over the page like a highlighter, so the words still show through.
                    .blendMode(.multiply)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in tapped(at: point) }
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

    private struct Mark {
        let rect: CGRect
        let color: Color
    }

    private var ownMarks: [Mark] {
        // Drawings and typed words need a page held whole; replies show nothing of their own.
        kept.filter { $0.mark.parent == nil && $0.mark.stroke == nil && $0.mark.kind != .text }.flatMap { version in
            version.mark.spots.filter { $0.page == index }.flatMap(\.rects).map { kept in
                var rect = pdf.viewRect(kept.rect, page: index, width: width)
                if version.mark.kind == .underline {
                    rect = CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2)
                }
                return Mark(rect: rect, color: PDFMarks.token(version.mark.color, kind: version.mark.kind).color)
            }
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
        guard let follow, let text = pdf.textPage(index) else { return }
        let page = text.page
        let character = page.characterIndex(at: onPage)
        guard character != NSNotFound, let offset = follow.map.offset(page: index, character: character) else { return }
        follow.onTap(offset)
    }
}
