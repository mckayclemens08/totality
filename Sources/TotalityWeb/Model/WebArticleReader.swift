import Foundation
import TotalityCore
import WebKit

/// Reads one public page for another module, with the same script as "Save to Reader". The page is
/// downloaded without cookies, up to a size and a time, then laid out with its own scripts off and
/// nothing else allowed to load, so it leaves no tab, history or site data.
public struct WebArticleReader: ArticleReading {
    public typealias Fetch = @Sendable (URL) async -> (Data, HTTPURLResponse)?

    static let maxBytes = 3_000_000
    static let minCharacters = 500
    static let maxCharacters = 40_000
    private let fetch: Fetch

    public init() { self.init(fetch: Self.download) }
    init(fetch: @escaping Fetch) { self.fetch = fetch }

    public func articleText(at url: URL) async -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let (data, response) = await fetch(url), response.statusCode == 200, data.count <= Self.maxBytes,
              ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? ""),
              response.value(forHTTPHeaderField: "X-Robots-Tag")?.lowercased().contains("noarchive") != true,
              !Self.refuses(data)
        else { return nil }
        return await ArticlePage().read(data, encoding: response.textEncodingName ?? "utf-8", from: response.url ?? url)
    }

    static let download: Fetch = { url in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: HTTPSRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.expectedContentLength <= Int64(maxBytes) else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { return nil }
            }
            return (data, response)
        } catch {
            return nil
        }
    }

    /// The publisher's own marks: a paywall, or a request not to be kept. Read from the page's source.
    static let refusals = [
        #""isAccessibleForFree"\s*:\s*"?false"#,
        #"<meta\b(?=[^>]*\b(robots|googlebot)\b)[^>]*\bnoarchive\b"#,
        #"<meta\b(?=[^>]*article:content_tier)[^>]*\b(locked|metered)\b"#,
    ]

    static func refuses(_ data: Data) -> Bool {
        let source = String(decoding: data, as: UTF8.self)
        return refusals.contains { source.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

private final class HTTPSRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}

@MainActor
private final class ArticlePage: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Bool, Never>?
    private var started = false

    func read(_ data: Data, encoding: String, from url: URL) async -> String? {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        view.navigationDelegate = self
        var page = Data("<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'\">".utf8)
        page.append(data)
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            finish(false)
        }
        defer {
            timeout.cancel()
            view.stopLoading()
        }
        let ok = await withCheckedContinuation { done in
            loaded = done
            view.load(page, mimeType: "text/html", characterEncodingName: encoding, baseURL: url)
        }
        guard ok, await run("!!document.querySelector('article, main, [itemprop=articleBody]')", in: view) as? Bool == true,
              let text = await run(WebPage.readableScript, in: view) as? String else { return nil }
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard plain.count >= WebArticleReader.minCharacters else { return nil }
        return String(plain.prefix(WebArticleReader.maxCharacters))
    }

    private func run(_ script: String, in view: WKWebView) async -> (any Sendable)? {
        await withCheckedContinuation { (done: CheckedContinuation<(any Sendable)?, Never>) in
            view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value as String): done.resume(returning: value)
                case .success(let value as Bool): done.resume(returning: value)
                default: done.resume(returning: nil)
                }
            }
        }
    }

    private func finish(_ ok: Bool) {
        loaded?.resume(returning: ok)
        loaded = nil
    }

    /// Only the page handed in: no redirect, frame or refresh goes anywhere.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !started, action.targetFrame?.isMainFrame == true else { return .cancel }
        started = true
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }
}
