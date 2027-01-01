import SwiftUI

extension View {
    /// Swiping in from the left edge runs `action`, the way a pushed page goes back on iPhone. It's for a
    /// module's first page, where there's nothing pushed for the system's own swipe to go back to. Pages
    /// pushed on top cover this one, so they keep the system's swipe. Nil, or a Mac, adds nothing.
    ///
    /// `closesModule` is for a module's front page: the whole module follows the finger there, and pulling its
    /// header down closes it too. Every other page goes back one.
    public func edgeSwipeBack(_ action: (() -> Void)?, closesModule: Bool = false) -> some View {
        modifier(EdgeSwipeBack(action: action, closesModule: closesModule))
    }
}

private struct EdgeSwipeBack: ViewModifier {
    /// How far in from the edge a swipe has to start, matching the system's own.
    private static let edge = Space.s5
    /// How far it has to travel to count, or how fast it has to be thrown.
    private static let distance = Space.s8 * 2.5
    private static let throwSpeed = Space.s8 * 10

    let action: (() -> Void)?
    let closesModule: Bool
    @Environment(\.moduleDrag) private var moduleDrag
    /// Where the header starts on the screen, whether or not this page reaches up behind the clock.
    @State private var headerTop: CGFloat = 0

    private var drag: ModuleDrag? { closesModule && action != nil ? moduleDrag : nil }

    func body(content: Content) -> some View {
        #if os(iOS)
        // One structure whether or not there's an action. Switching between two branches would rebuild
        // `content` from scratch, and a view that hosts a shared UIKit view (the Web page) would lose it.
        // The page doesn't follow the finger: home isn't drawn underneath, so it would uncover a blank.
        content
            .overlay(alignment: .leading) {
                // A thin strip on the edge, so a swipe there never reaches rows or their swipe actions.
                Color.clear
                    .frame(width: action == nil ? 0 : Self.edge)
                    .contentShape(Rectangle())
                    .gesture(swipe(then: action ?? {}), including: action == nil ? .none : .all)
                    .allowsHitTesting(action != nil)
                    .accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self) { max($0.frame(in: .global).minY, $0.safeAreaInsets.top) } action: { top in
                // Not while the module is moving, when everything in it is smaller and lower.
                if moduleDrag?.kind == ModuleDrag.Kind.none || headerTop == 0 { headerTop = top }
            }
            // The blank part of a header counts too, not only its title and buttons.
            .contentShape(Rectangle())
            .simultaneousGesture(pullDown, including: drag == nil ? .subviews : .all)
        #else
        content
        #endif
    }

    /// Beside the page's own touches, so nothing in the header stops answering a tap.
    private var pullDown: some Gesture {
        DragGesture(minimumDistance: Space.s3, coordinateSpace: .global)
            .onChanged { value in
                let start = value.startLocation.y - headerTop
                guard start >= 0, start < Metric.headerButton + Space.s2 else { return }
                drag?.moved(value.translation, .pullHeader)
            }
            .onEnded { drag?.ended($0.translation, predicted: $0.predictedEndTranslation, .pullHeader) }
    }

    private func swipe(then action: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: Space.s2, coordinateSpace: .global)
            .onChanged { drag?.moved($0.translation, .edge) }
            .onEnded { value in
                if let drag {
                    drag.ended(value.translation, predicted: value.predictedEndTranslation, .edge)
                    return
                }
                let across = value.translation.width
                let thrown = value.predictedEndTranslation.width - across > Self.throwSpeed / 4
                guard across > abs(value.translation.height), across > Self.distance || (across > Self.edge && thrown) else {
                    return
                }
                action()
            }
    }
}
