import SwiftUI

/// The swipe that closes a module, which the module's front page makes and the module follows. Only the
/// front page has it: laid over every page, it took a chat's Back swipe and the tap on its title.
@MainActor @Observable
final class ModuleDrag {
    enum Kind { case none, edge, pullHeader }

    private(set) var offset: CGSize = .zero
    private(set) var kind: Kind = .none
    @ObservationIgnored var close: () -> Void = {}

    func moved(_ translation: CGSize, _ kind: Kind) {
        if self.kind == .none {
            let across = translation.width > abs(translation.height)
            let down = translation.height > abs(translation.width)
            guard kind == .edge ? across : down else { return }
            self.kind = kind
        }
        guard self.kind == kind else { return }
        offset = translation
    }

    func ended(_ translation: CGSize, predicted: CGSize, _ kind: Kind) {
        guard self.kind == kind else { return }
        let far = kind == .edge ? translation.width > 120 || predicted.width > 180
            : translation.height > 110 || predicted.height > 240
        if far { close() } else { settle() }
    }

    func settle() {
        withMotion(Motion.snappy) {
            offset = .zero
            kind = .none
        }
    }
}

extension EnvironmentValues {
    /// The open module this page is in, for its front page to close by a swipe.
    @Entry var moduleDrag: ModuleDrag?
}

/// Tile-to-module opening and interactive dismiss transition drawn over a living Home
/// (Rulings B1, B2, B3, B4, GAP-65). Never uses Apple's zoom transition and never takes snapshots.
/// Supports:
/// - Growing from the source tile rect and shrinking back into it.
/// - Reversing at any moment by swiping from the left edge or pulling the title bar down.
/// - Plain fade when Reduce Motion is enabled.
public struct ModuleOpenContainer<Content: View>: View {
    /// Source tile frame in the container's coordinate space, if opened from a tile.
    let sourceRect: CGRect?
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var closing = false
    @State private var drag = ModuleDrag()

    private var dragOffset: CGSize { drag.offset }
    private var dragKind: ModuleDrag.Kind { drag.kind }

    public init(
        sourceRect: CGRect?,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.sourceRect = sourceRect
        self.onDismiss = onDismiss
        self.content = content
    }

    public var body: some View {
        GeometryReader { proxy in
            let safeOrigin = proxy.frame(in: .global).origin
            let full = proxy.size
            let insets = proxy.safeAreaInsets
            let rect = sourceRect.flatMap { r -> CGRect? in
                guard r.width > 1 && r.height > 1 else { return nil }
                return CGRect(
                    x: r.minX - safeOrigin.x,
                    y: r.minY - safeOrigin.y,
                    width: r.width,
                    height: r.height
                )
            }
            let openProgress: CGFloat = (appeared && !closing) ? 1 : 0

            let dragScale: CGFloat = {
                switch dragKind {
                case .pullHeader:
                    let k = min(1, max(0, dragOffset.height) / 600)
                    return 1 - k * 0.12
                case .edge, .none:
                    return 1
                }
            }()

            let expandedRect = CGRect(
                x: -insets.leading,
                y: -insets.top,
                width: full.width + insets.leading + insets.trailing,
                height: full.height + insets.top + insets.bottom
            )

            let currentRect: CGRect = {
                guard !reduceMotion, let rect else {
                    return expandedRect
                }
                return CGRect(
                    x: rect.minX + (expandedRect.minX - rect.minX) * openProgress,
                    y: rect.minY + (expandedRect.minY - rect.minY) * openProgress,
                    width: rect.width + (expandedRect.width - rect.width) * openProgress,
                    height: rect.height + (expandedRect.height - rect.height) * openProgress
                )
            }()

            let cornerRadius: CGFloat = {
                if dragKind == .pullHeader && dragOffset.height > 0 {
                    return Radius.lg + Space.s1
                }
                guard !reduceMotion, rect != nil else { return 0 }
                return Radius.tile * (1 - openProgress)
            }()

            content()
                .environment(\.moduleDrag, drag)
                .frame(width: full.width, height: full.height)
                .mask(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .frame(width: max(1, currentRect.width), height: max(1, currentRect.height))
                        .offset(x: currentRect.minX, y: currentRect.minY)
                }
                .scaleEffect(dragScale)
                .offset(
                    x: dragKind == .edge ? max(0, dragOffset.width) : 0,
                    y: dragKind == .pullHeader ? max(0, dragOffset.height) * 0.8 : 0
                )
                .opacity(reduceMotion ? Double(openProgress) : (openProgress > 0 ? 1 : 0.35))
                .onAppear {
                    drag.close = finishDismiss
                    withMotion(Motion.smooth) {
                        appeared = true
                    }
                }
        }
    }

    private func finishDismiss() {
        closing = true
        drag.settle()
        let delay = reduceMotion ? 0.18 : 0.28
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            onDismiss()
        }
    }
}

/// Captures a Home tile's global frame so `ModuleOpenContainer` can grow from and shrink back to it.
public struct TileFramePreferenceKey: PreferenceKey {
    public nonisolated(unsafe) static var defaultValue: [String: CGRect] = [:]
    public static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Reports this tile's frame in global coordinates for the tile-to-module grow transition.
    public func reportTileFrame(id: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: TileFramePreferenceKey.self, value: [id: proxy.frame(in: .global)])
            }
        }
    }
}
