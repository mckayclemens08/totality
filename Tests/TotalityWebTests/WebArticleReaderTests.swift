import Foundation
import Testing
@testable import TotalityWeb

@Suite("Reading a publisher's page to keep")
struct WebArticleReaderTests {
    private let url = URL(string: "https://example.com/story")!
    private let paragraph = "<p>" + String(repeating: "Snow is falling in the canyons. ", count: 30) + "</p>"

    private func reader(_ html: String, status: Int = 200, headers: [String: String] = [:]) -> WebArticleReader {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: headers.merging(["Content-Type": "text/html"]) { one, _ in one })!
        let data = Data(html.utf8)
        return WebArticleReader { _ in (data, response) }
    }

    @Test func theArticleComesBackAsPlainText() async {
        let html = "<html><body><nav>Menu</nav><article><h1>Storm</h1>\(paragraph)"
            + "<script>document.body.innerHTML = 'changed'</script></article></body></html>"
        let text = await reader(html).articleText(at: url)
        #expect(text?.hasPrefix("Storm") == true)
        #expect(text?.contains("<") == false)
        #expect(text?.contains("Menu") == false)
    }

    @Test func aPublisherWhoSaysNoIsBelieved() async {
        let body = "<article>\(paragraph)</article>"
        let paywall = #"<script type="application/ld+json">{"isAccessibleForFree": false}</script>"#
        #expect(await reader(paywall + body).articleText(at: url) == nil)
        #expect(await reader(#"<meta name="robots" content="noarchive">"# + body).articleText(at: url) == nil)
        #expect(await reader(body, headers: ["X-Robots-Tag": "noarchive"]).articleText(at: url) == nil)
        let metered = #"<meta content="metered" property="article:content_tier">"#
        #expect(await reader(metered + body).articleText(at: url) == nil)
        #expect(await reader(body, status: 402).articleText(at: url) == nil)
        #expect(await reader("<div>\(paragraph)</div>").articleText(at: url) == nil)
    }

    @Test func onlySecurePagesAreRead() async {
        #expect(await reader("<article>\(paragraph)</article>").articleText(at: URL(string: "http://example.com")!) == nil)
    }
}
