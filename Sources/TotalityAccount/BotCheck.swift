#if os(iOS)
import SwiftUI
import TotalityUI
import WebKit

/// The check that a person, not a program, is signing up or in (decision B11). It's Cloudflare
/// Turnstile, on a small page of Totality's own (`web/invite/site/check.html`). Usually nobody sees it:
/// the page answers by itself, and it's shown only when Cloudflare wants a tap.
///
/// The page gets no username and no password. It gives back a pass that works once, which goes to the
/// account server with the sign-in. The page says so when the check is switched off, and then there's no
/// pass. The server decides whether one is needed.
@MainActor
final class BotCheck: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let page = URL(string: "https://invite.usetotality.com/check?for=account")!
    /// How long the page may take to say anything before signing in goes ahead without a pass.
    static let patience: Duration = .seconds(10)

    private var web: WKWebView?
    private var cover: UIView?
    private var answer: CheckedContinuation<String?, Never>?
    private var timeout: Task<Void, Never>?

    static func pass() async -> String? {
        await BotCheck().run()
    }

    private func run() async -> String? {
        guard let window = Self.window else { return nil }
        let configuration = WKWebViewConfiguration()
        // Nothing it stores outlives the check.
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(self, name: "check")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 90), configuration: configuration)
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        window.insertSubview(web, at: 0)
        self.web = web
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: Self.patience) } catch { return }
            self?.finish(nil)
        }
        return await withCheckedContinuation { continuation in
            answer = continuation
            web.load(URLRequest(url: Self.page))
        }
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == Self.page.host() else { return }
        switch BotCheckAnswer(message.body) {
        case .passed(let token): finish(token)
        case .asking: ask()
        case .off, .failed: finish(nil)
        case nil: break
        }
    }

    /// Shows the page over everything, because it wants a tap. Tapping outside gives up.
    private func ask() {
        guard let web, let window = web.window, cover == nil else { return }
        timeout?.cancel()
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Behind the page rather than around it, so a tap on the check itself isn't taken for one outside.
        let outside = UIControl(frame: cover.bounds)
        outside.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        outside.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        outside.addTarget(self, action: #selector(giveUp), for: .touchUpInside)
        outside.isAccessibilityElement = true
        outside.accessibilityLabel = "Cancel"
        outside.accessibilityTraits = .button
        cover.addSubview(outside)
        cover.accessibilityViewIsModal = true
        window.addSubview(cover)
        web.removeFromSuperview()
        web.alpha = 1
        web.isUserInteractionEnabled = true
        web.accessibilityElementsHidden = false
        web.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
        web.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
        web.backgroundColor = Theme.current.surface.platformColor
        web.layer.cornerRadius = Radius.card
        web.clipsToBounds = true
        cover.addSubview(web)
        self.cover = cover
        UIAccessibility.post(notification: .screenChanged, argument: web)
    }

    @objc private func giveUp() { finish(nil) }

    private func finish(_ pass: String?) {
        guard let answer else { return }
        self.answer = nil
        timeout?.cancel()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.stopLoading()
        web?.removeFromSuperview()
        cover?.removeFromSuperview()
        answer.resume(returning: pass)
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError _: any Error) { finish(nil) }
    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError _: any Error) { finish(nil) }
    func webViewWebContentProcessDidTerminate(_: WKWebView) { finish(nil) }

    /// It's one page. A link in it opens nothing.
    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        return action.request.url == Self.page ? .allow : .cancel
    }
}
#endif

/// What the check page said.
enum BotCheckAnswer: Equatable {
    case off, asking, failed
    case passed(String)

    init?(_ body: Any) {
        guard let said = body as? [String: Any], let state = said["state"] as? String else { return nil }
        switch state {
        case "off": self = .off
        case "asking": self = .asking
        case "failed": self = .failed
        case "passed":
            guard let token = said["token"] as? String, !token.isEmpty, token.count <= 2_048 else { return nil }
            self = .passed(token)
        default: return nil
        }
    }
}
