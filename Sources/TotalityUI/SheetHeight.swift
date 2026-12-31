import SwiftUI
#if os(iOS)
import UIKit
#endif

/// How tall a sheet opens: as tall as what's in it, up to the whole screen, and it can always be pulled up.
/// Every sheet with a `sheetHeader` follows it. `halfSheet` and a sheet's own detents, set around it, win, and
/// `fullSheet` keeps an editor or a picker at full height.
public enum SheetHeight {
    /// Over this share of the screen a sheet is simply full.
    static let full: CGFloat = 0.9

    /// The height that shows all of a sheet, or nil for full height: also when there's nothing to measure yet.
    /// `total` is the sheet as it stands and `viewport` the part of it that scrolls, so what's left over is
    /// the header and any bar, which stay the same however tall the sheet is.
    public static func fitted(total: CGFloat, viewport: CGFloat, content: CGFloat, screen: CGFloat) -> CGFloat? {
        guard total > 0, viewport > 0, content > 0, total >= viewport else { return nil }
        let needed = (total - viewport + content).rounded(.up)
        return needed < screen * full ? needed : nil
    }

    /// The height to take after a new measurement. A point either way is left alone, so measuring can't
    /// chase itself.
    public static func settled(_ new: CGFloat?, after old: CGFloat?) -> CGFloat? {
        if let new, let old, abs(new - old) <= 1 { return old }
        return new
    }
}

extension View {
    /// An editor or a picker: it opens full height however little is in it yet. Set around the sheet, it wins
    /// over the measured height.
    public func fullSheet() -> some View { presentationDetents([.large]) }

    /// The rule for a sheet frame that places its own `ModuleHeader` instead of using `sheetHeader`.
    public func sheetFitsContent() -> some View { modifier(FitsContent()) }
}

private struct FitsContent: ViewModifier {
    @State private var fitted: CGFloat?

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.isUnderGrabber) { if fitted != nil { $0 = true } }
            .modifier(FittedSheet(fitted: $fitted))
    }
}

/// What the scrolling part of a sheet measures.
private struct Scrolled: Equatable {
    var viewport: CGFloat
    var content: CGFloat
    var isVertical: Bool
}

struct FittedSheet: ViewModifier {
    @Binding var fitted: CGFloat?
    @State private var total: CGFloat = 0
    @State private var scrolled = Scrolled(viewport: 0, content: 0, isVertical: true)
    @State private var screen: CGFloat = 0
    @State private var detent = PresentationDetent.large

    func body(content: Content) -> some View {
        measured(content)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { total = $0; fit() }
            #if os(iOS)
            // Zero anywhere but a sheet, so a pushed page is left as it is.
            .background(SheetProbe { screen = $0; fit() })
            #endif
            .modifier(SheetDetents(fitted: fitted, detent: $detent))
    }

    @ViewBuilder private func measured(_ content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: Scrolled.self) { geometry in
                Scrolled(
                    viewport: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom,
                    content: geometry.contentSize.height,
                    // A strip of chips scrolling sideways says nothing about how tall the sheet is.
                    isVertical: geometry.contentSize.width <= geometry.containerSize.width + 1)
            } action: { _, new in
                guard new.isVertical else { return }
                scrolled = new
                fit()
            }
        } else {
            content
        }
    }

    private func fit() {
        let new = screen == 0 ? nil
            : SheetHeight.fitted(total: total, viewport: scrolled.viewport, content: scrolled.content, screen: screen)
        let next = SheetHeight.settled(new, after: fitted)
        guard next != fitted else { return }
        // Someone who pulled it up keeps it up.
        let wasFitted = detent == fitted.map { .height($0) } || fitted == nil
        fitted = next
        if let next, wasFitted { detent = .height(next) } else if next == nil { detent = .large }
    }
}

/// Before iOS 18 nothing is measured, so nothing is set: `fitsSheet` still works there.
private struct SheetDetents: ViewModifier {
    let fitted: CGFloat?
    @Binding var detent: PresentationDetent

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content
                .presentationDetents(fitted.map { [.height($0), .large] } ?? [.large], selection: $detent)
                .presentationDragIndicator(fitted == nil ? .automatic : .visible)
        } else {
            content
        }
    }
}

#if os(iOS)
/// Says how tall the screen is, and only when the view it's in is part of a sheet.
private struct SheetProbe: UIViewRepresentable {
    let found: (CGFloat) -> Void

    final class Probe: UIView {
        var found: ((CGFloat) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            var next: UIResponder? = self
            while let responder = next, !(responder is UIViewController) { next = responder.next }
            guard var page = next as? UIViewController else { return }
            while let parent = page.parent { page = parent }
            let style = page.modalPresentationStyle
            guard page.presentingViewController != nil, style != .fullScreen, style != .overFullScreen else { return }
            let height = window.bounds.height
            // Not while SwiftUI is still building the page.
            Task { @MainActor in self.found?(height) }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.found = found
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.found = found }
}
#endif
