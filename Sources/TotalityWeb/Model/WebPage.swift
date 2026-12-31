import TotalityUI
import WebKit
#if os(iOS)
import UIKit
#endif

/// Why a page didn't load.
public enum WebPageFailure: Equatable, Sendable {
    case offline, insecure, other

    public var title: String {
        switch self {
        case .offline: "You're offline"
        case .insecure: "This site's security certificate isn't valid"
        case .other: "This page didn't load"
        }
    }

    public var detail: String {
        switch self {
        case .offline: "Check your connection and try again."
        case .insecure: "Someone could be reading what you send it, so Totality won't open it."
        case .other: "The site didn't answer. It may be down."
        }
    }

    public var canRetry: Bool { self != .insecure }

    static func of(_ error: any Error) -> WebPageFailure? {
        let error = error as NSError
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return nil }
        // A link handed off to a download or another app stops the page. That isn't a failure.
        guard error.domain != "WebKitErrorDomain" || error.code != 102 else { return nil }
        guard error.domain == NSURLErrorDomain else { return .other }
        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            return .offline
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorSecureConnectionFailed, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired:
            return .insecure
        default:
            return .other
        }
    }
}

/// An alert a page raised. Pages wait on these, so one left unanswered would hang the site.
@MainActor
public struct WebDialog: Identifiable {
    public enum Kind {
        case alert
        case confirm
        case prompt(placeholder: String)
        /// Allow or not, for the camera, microphone or location.
        case permission
    }

    public let id = UUID()
    public let site: String
    public let message: String
    public let kind: Kind
    /// True or false for the buttons, with the text typed when there's a prompt.
    let answer: @MainActor (Bool, String?) -> Void
}

/// One web page, with its own engine state. Pages get no route into Totality: there's no message
/// handler, no injected script, and no shared storage with the app, so nothing on a page can reach the
/// person's sign-in, keys, or content.
@MainActor
@Observable
public final class WebPage: NSObject {
    public let webView: WKWebView
    public let isPrivate: Bool

    public private(set) var title = ""
    /// A different document always gets a new opaque selection ID.
    public private(set) var askID = UUID()
    var canReadDisplayedPage: Bool { !isLoading && failure == nil && committedURL != nil && committedURL == webView.url }
    /// What the address box shows: the page on screen, or where the person just asked to go.
    public private(set) var url: URL?
    public private(set) var progress = 0.0
    public private(set) var isLoading = false
    /// The page is held back until the blocking list is ready.
    public private(set) var isWaiting = false
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    /// False when any part of the page came over plain HTTP.
    public private(set) var isSecure = true
    public private(set) var failure: WebPageFailure?
    public var dialog: WebDialog?
    /// A link that belongs to another app, waiting for the person to agree.
    public var leaving: URL?

    /// A page finished loading.
    @ObservationIgnored var onVisit: ((URL, String) -> Void)?
    /// A tapped link is opening in this page's own tab.
    @ObservationIgnored var onFollow: (() -> Void)?
    /// The page about to load is such a link's.
    @ObservationIgnored private var isFollowing = false
    /// That page, until it arrives. A link that turns out to be a download never does.
    @ObservationIgnored private var followed: WKNavigation?
    /// A tapped link to another site, being loaded again by us so it can't open that site's app.
    @ObservationIgnored private var keptHere: URL?
    /// A small picture of a page that finished loading. Never taken in a private tab.
    @ObservationIgnored var onPreview: ((Data) -> Void)?
    /// A tap on a page asked for a new tab. Returns its web view, which has to use this configuration.
    @ObservationIgnored var onNewTab: ((WKWebViewConfiguration, URLRequest) -> WKWebView?)?
    /// The person chose to open a link in a new tab, and whether that tab is private.
    @ObservationIgnored var onOpenInTab: ((URL, Bool) -> Void)?
    /// A link turned out to be a file, and the person agreed to keep it.
    @ObservationIgnored var onDownload: ((WKDownload, String) -> URL?)?
    /// A site asked to use the camera, microphone or location. Says whether it may.
    @ObservationIgnored var onPermission: (@MainActor (String, [WebPermission]) async -> Bool)?
    /// Whether the person turned blocking off for this site.
    @ObservationIgnored var isUnblocked: (String) -> Bool = { _ in false }
    /// Waits for the list that's still being compiled, so the first page isn't loaded without it.
    @ObservationIgnored var rulesBeforeLoading: (@MainActor () async -> WKContentRuleList?)?
    /// Ads and trackers to stop. Set once WebKit has compiled them.
    @ObservationIgnored var rules: WKContentRuleList? {
        didSet {
            guard rules !== oldValue else { return }
            if rulesOn { webView.configuration.userContentController.removeAllContentRuleLists() }
            rulesOn = false
            applyRules(for: url)
        }
    }
    private var rulesOn = false
    var blockingIsOn: Bool { rulesOn }
    /// Asks phones' sites for the full version on the next load.
    public var wantsDesktopSite = false

    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    /// The page really on screen. `webView.url` moves as a load starts, before the new site has answered,
    /// so a page could wear another site's name while its own form stays live.
    @ObservationIgnored private var committedURL: URL?

    public static func configuration(isPrivate: Bool, store: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = isPrivate ? .nonPersistent() : store
        // A page can open a tab only from a tap. WebKit enforces that when this is off.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.upgradeKnownHostsToHTTPS = true
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        #endif
        return configuration
    }

    public init(configuration: WKWebViewConfiguration, isPrivate: Bool) {
        self.isPrivate = isPrivate
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self, weak refresh] _ in
            self?.reload()
            refresh?.endRefreshing()
        }, for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        webView.isFindInteractionEnabled = true
        #endif
        watch()
    }

    private func watch() {
        let refresh: @Sendable (WKWebView) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        watches = [
            webView.observe(\.title) { view, _ in refresh(view) },
            webView.observe(\.url) { view, _ in refresh(view) },
            webView.observe(\.estimatedProgress) { view, _ in refresh(view) },
            webView.observe(\.isLoading) { view, _ in refresh(view) },
            webView.observe(\.canGoBack) { view, _ in refresh(view) },
            webView.observe(\.canGoForward) { view, _ in refresh(view) },
            webView.observe(\.hasOnlySecureContent) { view, _ in refresh(view) },
        ]
    }

    private func refresh() {
        title = webView.title ?? ""
        if !webView.isLoading { commit() }
        progress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isSecure = webView.url == nil || webView.hasOnlySecureContent
    }

    private func commit() {
        committedURL = webView.url ?? committedURL
        url = webView.url ?? url
    }

    public func load(_ url: URL) {
        askID = UUID()
        failure = nil
        self.url = url
        webView.load(URLRequest(url: url))
    }

    public func reload() {
        askID = UUID()
        failure = nil
        if webView.url == nil, let url { load(url) } else { webView.reload() }
    }

    public func stop() { webView.stopLoading() }

    /// Must run before a page starts, because WebKit applies rules as a load begins.
    func applyRules(for target: URL?) {
        guard let rules else { return }
        let wanted = !(WebSite.key(target).map(isUnblocked) ?? false)
        guard wanted != rulesOn else { return }
        let controller = webView.configuration.userContentController
        if wanted { controller.add(rules) } else { controller.remove(rules) }
        rulesOn = wanted
    }

    // MARK: Reading a page

    private static let zooms: [CGFloat] = [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]

    public func zoom(in larger: Bool) {
        let now = webView.pageZoom
        let next = larger ? Self.zooms.first { $0 > now } : Self.zooms.last { $0 < now }
        if let next { webView.pageZoom = next }
    }

    #if os(iOS)
    /// Apple's own find bar, because a selection doesn't show while the keyboard is in a field of ours.
    public func showFindBar() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }
    #endif

    /// Selects the next match, and says whether there was one.
    public func find(_ text: String, backwards: Bool = false) async -> Bool {
        guard !text.isEmpty else { return false }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        return await withCheckedContinuation { done in
            webView.find(text, configuration: configuration) { done.resume(returning: $0.matchFound) }
        }
    }

    public func printPage() {
        #if os(iOS)
        let controller = UIPrintInteractionController.shared
        controller.printFormatter = webView.viewPrintFormatter()
        controller.present(animated: true)
        #elseif os(macOS)
        let operation = webView.printOperation(with: .shared)
        operation.view?.frame = webView.bounds
        operation.runModal(for: webView.window ?? NSWindow(), delegate: nil, didRun: nil, contextInfo: nil)
        #endif
    }

    /// Reads only on a Save tap or an authorized Ask turn, in a script world pages can't see or change.
    /// It takes text the page shows and never form fields or editable areas, so nothing typed into a page is read.
    func readableText() async throws -> (title: String, body: String) {
        let text = try await withCheckedThrowingContinuation { (done: CheckedContinuation<String, any Error>) in
            webView.evaluateJavaScript(Self.readableScript, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): done.resume(returning: value as? String ?? "")
                case .failure(let error): done.resume(throwing: error)
                }
            }
        }
        return (title, text)
    }

    static let readableScript = """
    (() => {
      const root = document.querySelector('article') || document.querySelector('main') || document.body;
      if (!root) return '';
      const noise = 'nav, aside, footer, form, button, [role=navigation], [aria-hidden=true]';
      const blocks = 'h1, h2, h3, h4, h5, h6, p, li, blockquote, pre, figcaption';
      const lines = [];
      for (const block of root.querySelectorAll(blocks)) {
        if (block.closest(noise) || block.isContentEditable || block.querySelector(blocks) || !block.getClientRects().length) continue;
        const line = block.innerText.trim();
        if (line) lines.push(line);
      }
      const text = lines.join('\\n\\n');
      if (text.length >= 200 || root.isContentEditable || root.querySelector('[contenteditable]')) return text;
      return root.innerText.trim();
    })()
    """
    public func goBack() { failure = nil; webView.goBack() }
    public func goForward() { failure = nil; webView.goForward() }

    public func answer(_ dialog: WebDialog, _ agreed: Bool, text: String? = nil) {
        self.dialog = nil
        dialog.answer(agreed, text)
    }

    /// Only ordinary web addresses stay in the page. These stay too, because pages use them for their own parts.
    private static let pageSchemes: Set<String> = ["http", "https", "about", "blob", "data"]

    /// A link to another part of the page being read.
    private static func samePage(_ target: URL, _ current: URL?) -> Bool {
        func bare(_ url: URL?) -> String? { url?.absoluteString.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init) }
        return bare(target) == bare(current)
    }

    /// The app a link would open. The names are ours: a page only chooses which kind of link it is.
    static func appName(for url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "maps": "Maps"
        case "tel": "Phone"
        case "sms": "Messages"
        case "mailto": "Mail"
        case "facetime", "facetime-audio": "FaceTime"
        default: "another app"
        }
    }

    /// The real site of the page on screen, for the header. Never anything a page wrote.
    var siteName: String {
        url?.host(percentEncoded: true)?.replacing(/^www\./, with: "") ?? "Web page"
    }

    /// Nil when another question is already up, which the site has to live with and nobody remembers.
    func askPermission(_ kinds: [WebPermission], for site: String) async -> Bool? {
        guard dialog == nil else { return nil }
        let name = URL(string: site)?.host() ?? site
        let what = kinds.map(\.rawValue).joined(separator: " and ")
        return await withCheckedContinuation { done in
            dialog = WebDialog(site: name, message: "Let \(name) use your \(what)?", kind: .permission) { agreed, _ in done.resume(returning: agreed) }
        }
    }

    /// Who's asking: the frame's own site, and the page around it when that's someone else.
    static func permissionSite(scheme: String, host: String, port: Int, page: URL?) -> String {
        let asking = "\(scheme)://\(host)" + (port == 0 ? "" : ":\(port)")
        guard let top = page?.host()?.lowercased(), top != host.lowercased() else { return asking }
        return "\(asking) on \(top)"
    }

    private func decide(_ kinds: [WebPermission], _ origin: WKSecurityOrigin) async -> WKPermissionDecision {
        let site = Self.permissionSite(scheme: origin.protocol, host: origin.host, port: origin.port, page: url)
        return await onPermission?(site, kinds) == true ? .grant : .deny
    }

    /// Nothing is written until this is a yes.
    func agreesToDownload(_ name: String) async -> Bool {
        // A page is waiting on the dialog showing now, and replacing it would hang that page.
        guard dialog == nil else { return false }
        let type = (name as NSString).pathExtension
        let what = type.isEmpty ? name : "this .\(type) file, \(name)"
        return await withCheckedContinuation { done in
            dialog = WebDialog(site: site, message: "Download \(what)?", kind: .confirm) { agreed, _ in done.resume(returning: agreed) }
        }
    }

    private var site: String {
        committedURL?.host()?.replacing(/^www\./, with: "") ?? "This page"
    }

    private func shown(_ error: any Error) {
        failure = WebPageFailure.of(error)
    }
}

extension WebPage: WKNavigationDelegate {
    public func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = wantsDesktopSite ? .desktop : .recommended
        if rules == nil, action.targetFrame?.isMainFrame == true, let rulesBeforeLoading {
            isWaiting = true
            defer { isWaiting = false }
            if let ready = await rulesBeforeLoading() { rules = ready }
        }
        return (policy(for: action), preferences)
    }

    private func policy(for action: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let target = action.request.url, let scheme = target.scheme?.lowercased() else { return .cancel }
        guard Self.pageSchemes.contains(scheme) else {
            // A site can't hand off to another app by itself. `file:` and the like are simply refused.
            if action.navigationType == .linkActivated, !["file", "ftp"].contains(scheme) { leaving = target }
            return .cancel
        }
        let tapped = action.navigationType == .linkActivated && !action.shouldPerformDownload
        // A tap on a link to another site can make iOS open that site's app. A load we ask for can't.
        if tapped, ["http", "https"].contains(scheme), action.request.httpMethod == "GET", target.host() != committedURL?.host() {
            if action.targetFrame == nil, let onOpenInTab {
                onOpenInTab(target, false)
                return .cancel
            }
            if action.targetFrame?.isMainFrame == true {
                keptHere = target
                webView.load(action.request)
                return .cancel
            }
        }
        if action.targetFrame?.isMainFrame == true {
            applyRules(for: target)
            isFollowing = (tapped || keptHere == target) && !Self.samePage(target, committedURL)
            keptHere = nil
        }
        return action.shouldPerformDownload ? .download : .allow
    }

    /// Anything WebKit can't show becomes a download, along with whatever a site marks as one.
    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        if disposition?.lowercased().hasPrefix("attachment") == true { return .download }
        return response.canShowMIMEType ? .allow : .download
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        ask(about: download)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        ask(about: download)
    }

    /// A site can start a download by itself, so nothing is written until the person agrees.
    private func ask(about download: WKDownload) {
        download.delegate = self
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        askID = UUID()
        failure = nil
        followed = isFollowing ? navigation : nil
        isFollowing = false
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        askID = UUID()
        commit()
        if let followed, followed === navigation { onFollow?() }
        followed = nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refresh()
        if let url = webView.url { onVisit?(url, webView.title ?? "") }
        takePreview()
    }

    private func takePreview() {
        guard !isPrivate, onPreview != nil, webView.bounds.width > 0 else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 240
        configuration.afterScreenUpdates = false
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            #if os(iOS)
            let data = image?.jpegData(compressionQuality: 0.4)
            #else
            let data = image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
                .representation(using: .jpeg, properties: [.compressionFactor: 0.4])
            #endif
            if let data { self?.onPreview?(data) }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        shown(error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        shown(error)
    }

    /// A crashed page would otherwise stay blank.
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reload()
    }
}

extension WebPage: WKDownloadDelegate {
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let name = WebDownloadFolder.safeName(suggestedFilename)
        return await agreesToDownload(name) ? onDownload?(download, name) : nil
    }
}

extension WebPage: WKUIDelegate {
    public func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        let kinds: [WebPermission] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        return await decide(kinds, origin)
    }

    /// Before iOS 27 WebKit asks about location by itself and keeps its own answer.
    @available(iOS 27.0, macOS 27.0, *)
    public func webView(
        _ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo
    ) async -> WKPermissionDecision {
        await decide([.location], origin)
    }

    /// WebKit only asks after a tap, because `javaScriptCanOpenWindowsAutomatically` is off.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        onNewTab?(configuration, action.request)
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            dialog = WebDialog(site: site, message: message, kind: .alert) { _, _ in done.resume() }
        }
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { done in
            dialog = WebDialog(site: site, message: message, kind: .confirm) { agreed, _ in done.resume(returning: agreed) }
        }
    }

    public func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        await withCheckedContinuation { done in
            dialog = WebDialog(site: site, message: prompt, kind: .prompt(placeholder: defaultText ?? "")) { agreed, text in
                done.resume(returning: agreed ? text ?? "" : nil)
            }
        }
    }

    #if os(iOS)
    /// Holding a link. The menu's actions are all the person's own, so a page can't trigger them.
    public func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let url = elementInfo.linkURL else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Open in new tab", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self?.onOpenInTab?(url, false)
                },
                UIAction(title: "Open in private tab", image: UIImage(systemName: "eye.slash")) { _ in
                    self?.onOpenInTab?(url, true)
                },
                UIAction(title: "Copy link", image: UIImage(systemName: "doc.on.doc")) { _ in
                    Clipboard.copy(url)
                },
                UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    self?.share(url)
                },
            ])
        }
    }

    private func share(_ url: URL) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = webView
        var top = webView.window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        top?.present(sheet, animated: true)
    }
    #endif

    #if os(macOS)
    public func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.begin() == .OK ? panel.urls : nil
    }
    #endif
}
