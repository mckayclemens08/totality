import SwiftUI
import WebKit

/// The tab's own web view. The page owns it, so a tab keeps its place when the screen changes.
///
/// The web view sits inside a plain container that SwiftUI owns. When SwiftUI rebuilds this host, it makes
/// the new container first and then takes the old one down. If SwiftUI held the web view itself, taking the
/// old host down would pull the shared web view out of the new one and leave a blank page. With a container
/// in between, only the old container goes, and the new one claims the web view back on every update.
#if os(iOS)
struct WebPageHost: UIViewRepresentable {
    let page: WebPage

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        adopt(page.webView, into: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        adopt(page.webView, into: container)
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        // Leave the web view alone if a newer host already holds it.
        for view in container.subviews { view.removeFromSuperview() }
    }

    private func adopt(_ webView: WKWebView, into container: UIView) {
        guard webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }
}
#else
struct WebPageHost: NSViewRepresentable {
    let page: WebPage

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        adopt(page.webView, into: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        adopt(page.webView, into: container)
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        for view in container.subviews { view.removeFromSuperview() }
    }

    private func adopt(_ webView: WKWebView, into container: NSView) {
        guard webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}
#endif
