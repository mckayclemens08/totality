import SwiftUI
import TotalityCore

extension Motion {
    /// A photo arriving over its blurry stand-in.
    public static let photoFade = Animation.easeIn(duration: 0.2)
    /// How long a load may take before its page shape shows, so a fast one never flashes.
    public static let shapeWait = Duration.milliseconds(150)
}

/// The one way a picture arrives: its blur code (or a quiet placeholder) until it's here, then a short
/// fade. A picture already in memory on first draw, or under Reduce Motion, is there at once. The caller
/// gives it its size, so nothing moves when it lands.
public struct FadingPicture<Picture: View, Placeholder: View>: View {
    private let image: CGImage?
    private let blur: Data?
    private let picture: (CGImage) -> Picture
    private let placeholder: Placeholder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ image: CGImage?, blur: Data? = nil,
                @ViewBuilder picture: @escaping (CGImage) -> Picture,
                @ViewBuilder placeholder: () -> Placeholder) {
        self.image = image
        self.blur = blur
        self.picture = picture
        self.placeholder = placeholder()
    }

    public var body: some View {
        ZStack {
            if let image {
                picture(image).transition(reduceMotion ? .identity : .opacity)
            } else if let soft = BlurCode.image(blur) {
                Image(soft, scale: 1, label: Text("Photo loading")).resizable().interpolation(.high)
            } else {
                placeholder
            }
        }
        .motion(Motion.photoFade, value: image != nil)
    }
}

/// A still, quiet outline of the page that's on its way, made from the same cards as the real one. It
/// appears only once a load has taken a moment, and VoiceOver hears one word.
public struct PageShape: View {
    public enum Kind: Sendable {
        /// Rows with a small picture, as one card.
        case list
        /// Post-like cards with a picture.
        case cards
        /// Square tiles, three across.
        case grid
        /// One large figure or picture over lines of text.
        case detail
    }

    private let kind: Kind
    @State private var shows = false
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 14

    public init(_ kind: Kind) { self.kind = kind }

    public var body: some View {
        shape
            .opacity(shows ? 1 : 0)
            .task {
                try? await Task.sleep(for: Motion.shapeWait)
                if !Task.isCancelled { shows = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
            .accessibilityHidden(!shows)
    }

    @ViewBuilder private var shape: some View {
        switch kind {
        case .list:
            VStack(alignment: .leading, spacing: Space.s4) {
                ForEach(0..<5, id: \.self) { _ in row(Radius.sm) }
            }
            .itemCard()
        case .cards:
            VStack(spacing: Space.s5) {
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: Space.s3) {
                        row(Metric.headerButton / 2)
                        block(Radius.md).aspectRatio(4.0 / 5, contentMode: .fit)
                        bar(0.8)
                    }
                    .itemCard()
                }
            }
        case .grid:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s2), count: 3), spacing: Space.s2) {
                ForEach(0..<9, id: \.self) { _ in block(Radius.sm).aspectRatio(1, contentMode: .fit) }
            }
        case .detail:
            VStack(alignment: .leading, spacing: Space.s3) {
                bar(0.5)
                block(Radius.md).aspectRatio(16.0 / 9, contentMode: .fit)
                bar(0.9)
                bar(0.8)
                bar(0.6)
            }
            .itemCard()
        }
    }

    private func row(_ radius: CGFloat) -> some View {
        HStack(spacing: Space.s3) {
            block(radius).frame(width: Metric.headerButton, height: Metric.headerButton)
            VStack(alignment: .leading, spacing: Space.s2) {
                bar(0.7)
                bar(0.45)
            }
        }
    }

    private func block(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.current.textPrimary.color.opacity(Glass.chip))
    }

    private func bar(_ fraction: CGFloat) -> some View {
        block(Radius.sm)
            .frame(height: line)
            .scaleEffect(x: fraction, y: 1, anchor: .leading)
    }
}

/// Holds back a change to something above what's being read (a banner, a late card) until the list is at
/// its top, so nothing moves under someone who has scrolled. Build the whole stack inside it.
public struct SteadyTop<Value: Equatable, Content: View>: View {
    private let value: Value
    private let page: AnyHashable?
    private let content: (Value) -> Content
    @State private var held: Value
    @State private var atTop = true

    /// `page` is whichever tab or filter is showing: changing it is the person's own move, so what's above
    /// changes with it at once.
    public init(_ value: Value, page: AnyHashable? = nil, @ViewBuilder content: @escaping (Value) -> Content) {
        self.page = page
        self.value = value
        self.content = content
        _held = State(initialValue: value)
    }

    public var body: some View {
        content(held)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView(axis: .vertical)).minY >= -1 } action: { atTop = $0 }
            .onChange(of: value) { _, new in if atTop { held = new } }
            .onChange(of: page) { held = value }
            .onChange(of: atTop) { _, top in if top { held = value } }
    }
}

extension View {
    /// Tells a screen whether its list is at the top, for banners that sit outside the list and so can't use
    /// `SteadyTop`. Before iOS 18 it stays true, and they change at once as before.
    @ViewBuilder
    public func reportsAtTop(_ atTop: Binding<Bool>) -> some View {
        if #available(iOS 18, macOS 15, *) {
            onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, top in
                atTop.wrappedValue = top
            }
        } else {
            self
        }
    }
}
