import Foundation
import Testing
import TotalityCore
import WebKit
@testable import TotalityWeb

@MainActor
@Suite struct WebBlockingTests {
    private func listFile() throws -> URL {
        try #require(Bundle.module(named: "blocklist"))
    }

    /// Each test gets its own compiled-list folder and takes it away again, whether it passes or not.
    private func withStore(_ run: (WKContentRuleListStore, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("web-blocking-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try #require(WKContentRuleListStore(url: folder.appendingPathComponent("compiled", isDirectory: true)))
        try await run(store, folder)
    }

    @Test("The list that ships is only whole-site block rules, within WebKit's limit")
    func shippedList() throws {
        let rules = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: listFile())) as? [[String: Any]])
        #expect(rules.count > 50_000)
        #expect(rules.count < 120_000)
        let shape = /\^\[\^:\]\+:\/\/\+\(\[\^:\/\]\+\\\.\)\?[a-z0-9\\.-]+\[:\/\]/
        for rule in rules {
            #expect((rule["action"] as? [String: String]) == ["type": "block"])
            let filter = try #require((rule["trigger"] as? [String: Any])?["url-filter"] as? String)
            #expect(filter.wholeMatch(of: shape) != nil)
        }
    }

    @Test("WebKit compiles the shipped list, and the second launch doesn't compile again")
    func compiles() async throws {
        let encoded = String(decoding: try Data(contentsOf: listFile()), as: UTF8.self)
        try await withStore { store, _ in
            let first = WebBlocker(store: store)
            await first.prepare(encoded: encoded, identifier: "list-a")
            #expect(first.rules != nil)
            let second = WebBlocker(store: store)
            await second.prepare(encoded: "not a list", identifier: "list-a")
            #expect(second.rules != nil)
        }
    }

    @Test("A second launch compiles nothing, and saving power or heat puts the first compile off")
    func compilesOnce() async throws {
        try await withStore { store, _ in
            let first = WebBlocker(store: store)
            let model = WebModel(client: nil, blocker: first)
            #expect(model.prepareBlockingAhead(isLowPower: true, heat: .nominal) == nil)
            #expect(model.prepareBlockingAhead(isLowPower: false, heat: .serious) == nil)
            #expect(first.compileCount == 0 && first.rules == nil)
            await model.prepareBlockingAhead(isLowPower: false, heat: .nominal)?.value
            #expect(first.rules != nil && first.compileCount == 1)

            let second = WebBlocker(store: store)
            await second.prepare()
            #expect(second.rules != nil && second.compileCount == 0)
        }
    }

    @Test("On a first run with no server, the first page waits for the list in the app")
    func firstPageIsBlocked() async throws {
        try await withStore { store, _ in
            let site = try LocalSite(pages: ["/": ("text/html", "", "<html><head><title>Trams</title></head><body></body></html>")])
            let blocker = WebBlocker(store: store, fetch: { throw URLError(.notConnectedToInternet) })
            let model = WebModel(client: nil, blocker: blocker)
            // Opened at once, before anything has had time to compile.
            model.open(try await site.url("/"))
            let page = try #require(model.current.page)
            for _ in 0..<6_000 where !site.requested.contains("/") { try await Task.sleep(for: .milliseconds(20)) }
            #expect(site.requested.contains("/"))
            #expect(blocker.listDate == WebBlocker.bundledDate)
            #expect(page.blockingIsOn)

            // An address that's on the shipped list, and that goes nowhere even if it weren't.
            let listed = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: true, store: .nonPersistent()), isPrivate: true)
            listed.rules = try #require(blocker.rules)
            let delegate = RefusalRecorder()
            let view = WKWebView(frame: .zero, configuration: listed.webView.configuration)
            view.navigationDelegate = delegate
            view.load(URLRequest(url: try #require(URL(string: "http://0.0.0.1/"))))
            for _ in 0..<1_000 where delegate.error == nil { try await Task.sleep(for: .milliseconds(20)) }
            let error = try #require(delegate.error as NSError?)
            #expect(error.domain == "WebKitErrorDomain" && error.code == 104, "\(error.domain) \(error.code)")
        }
    }

    @Test("A broken list leaves pages working, and keeps the list that was compiled before")
    func brokenList() async throws {
        try await withStore { store, _ in
            let good = WebBlocker(store: store)
            await good.prepare(encoded: Self.list("tracker"), identifier: "blocklist-old")
            let blocker = WebBlocker(store: store)
            await blocker.prepare(encoded: "not a list", identifier: "blocklist-new")
            #expect(blocker.rules == nil)
            let again = WebBlocker(store: store)
            await again.prepare(encoded: "not a list", identifier: "blocklist-old")
            #expect(again.rules != nil)
        }
    }

    private static func list(_ host: String) -> String {
        #"[{"trigger":{"url-filter":"^[^:]+://+([^:/]+\\.)?HOST[:/]"},"action":{"type":"block"}}]"#
            .replacingOccurrences(of: "HOST", with: host)
    }

    private final class Server: @unchecked Sendable {
        var answer: Data?
        var time = Date(timeIntervalSince1970: 2_000_000_000)
        var asked = 0
    }

    @Test("A newer list is asked for once a week, checked before it takes over, and kept after a relaunch")
    func weekly() async throws {
        try await withStore { store, folder in
            let server = Server()
            let made = Date(timeIntervalSince1970: 1_900_000_000)
            @MainActor func blocker() -> WebBlocker {
                WebBlocker(store: store, directory: folder.appendingPathComponent("list"), fetch: {
                    server.asked += 1
                    guard let answer = server.answer else { throw URLError(.notConnectedToInternet) }
                    return (answer, made)
                }, fewest: 1, now: { server.time })
            }
            let first = blocker()
            await first.prepare()
            #expect(first.listDate == WebBlocker.bundledDate)
            let shipped = first.rules?.identifier
            // Offline, an error page, and a rule that lets things through all leave the list alone.
            #expect(await !first.refresh())
            for bad in ["<html>Not found</html>", "[]", #"[{"trigger":{"url-filter":".*"},"action":{"type":"ignore-previous-rules"}}]"#] {
                server.answer = Data(bad.utf8)
                #expect(await !first.refresh())
            }
            #expect(first.rules?.identifier == shipped)
            #expect(first.listDate == WebBlocker.bundledDate)

            server.answer = Data(Self.list("ads.example").utf8)
            #expect(await first.refresh())
            #expect(first.rules?.identifier != shipped)
            #expect(first.listDate == made)

            let asked = server.asked
            server.time += WebBlocker.week - 1
            #expect(await !first.refresh())
            #expect(server.asked == asked)
            server.time += 1
            #expect(await !first.refresh())  // The same list again changes nothing.
            #expect(server.asked == asked + 1)

            let second = blocker()
            await second.prepare()
            #expect(second.rules?.identifier == first.rules?.identifier)
            #expect(second.listDate == made)
        }
    }

    @Test("A page that already has a list gets the newer one")
    func newerListReachesThePage() async throws {
        try await withStore { store, _ in
            let old = WebBlocker(store: store)
            await old.prepare(encoded: Self.list("one.example"), identifier: "list-c")
            let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: false, store: .nonPersistent()), isPrivate: false)
            page.isUnblocked = { $0 == "lisbon.example" }
            page.rules = try #require(old.rules)
            #expect(page.blockingIsOn)
            page.applyRules(for: URL(string: "https://www.lisbon.example"))
            #expect(!page.blockingIsOn)
            page.applyRules(for: URL(string: "https://porto.example"))
            #expect(page.blockingIsOn)
            let new = WebBlocker(store: store)
            await new.prepare(encoded: Self.list("two.example"), identifier: "list-d")
            page.rules = try #require(new.rules)
            #expect(page.blockingIsOn)
            page.rules = nil
            #expect(!page.blockingIsOn)
        }
    }

    @Test("Blocking turns off for one site and comes back, and the choice is sealed")
    func perSite() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let vault = WebVault(store: store, rootKey: key)
        let model = WebModel(client: nil, vault: vault)
        await model.use(account: "user-1")
        let site = URL(string: "https://www.lisbon.example/trams")!
        #expect(model.isBlocking(site))
        model.setBlocking(false, for: "lisbon.example")
        #expect(!model.isBlocking(site))
        #expect(model.isBlocking(URL(string: "https://porto.example")))
        #expect(model.unblockedSites == ["lisbon.example"])
        for _ in 0..<200 where try await vault.settings(for: "user-1").unblockedSites.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        let reopened = WebModel(client: nil, vault: WebVault(store: store, rootKey: key))
        await reopened.use(account: "user-1")
        #expect(!reopened.isBlocking(site))
        for name in try store.names() {
            #expect(!String(decoding: try #require(try store.read(name)), as: UTF8.self).contains("lisbon"))
        }
    }

}

@MainActor
@Suite struct WebDownloadTests {
    @Test("A site can't pick a name that reaches out of the folder", arguments: [
        ("../../secrets.txt", "secrets.txt"),
        ("..\\..\\boot.ini", "boot.ini"),
        ("/etc/passwd", "passwd"),
        (".hidden", "hidden"),
        ("report\u{0}.pdf", "report.pdf"),
        ("a:b*c?.pdf", "abc.pdf"),
        ("..", "Download"),
        ("", "Download"),
    ])
    func names(suggested: String, safe: String) {
        #expect(WebDownloadFolder.safeName(suggested) == safe)
    }

    @Test("A long name is cut and keeps its type")
    func longName() {
        let name = WebDownloadFolder.safeName(String(repeating: "a", count: 400) + ".pdf")
        #expect(name.count == WebDownloadFolder.nameLimit)
        #expect(name.hasSuffix(".pdf"))
    }

    @Test("A second file with the same name doesn't overwrite the first")
    func uniqueNames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = WebDownloadFolder(directory: directory)
        let first = try folder.destination(for: "tram.pdf")
        try Data("one".utf8).write(to: first)
        #expect(try folder.destination(for: "tram.pdf").lastPathComponent == "tram 2.pdf")
        #expect(folder.existing().map(\.lastPathComponent) == ["tram.pdf"])
    }

    @Test("Each account has its own downloads")
    func perAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let mine = root.appendingPathComponent(WebVault.siteID(for: "user-1").uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: mine.appendingPathComponent("tram.pdf"))

        let model = WebModel(client: nil, vault: WebVault(store: store, rootKey: key), downloads: root)
        await model.use(account: "user-1")
        #expect(model.downloads.map(\.filename) == ["tram.pdf"])
        await model.use(account: nil)
        #expect(model.downloads.isEmpty)
        await model.use(account: "user-1")
        #expect(model.downloads.map(\.filename) == ["tram.pdf"])
        await model.use(account: "user-2")
        #expect(model.downloads.isEmpty)
    }

    @Test("Downloads stay out of the device's backups")
    func outOfBackups() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try WebDownloadFolder(directory: directory).destination(for: "tram.pdf")
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test("Removing a download removes the file")
    func removal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = WebVault(store: MemoryBlobStore(), rootKey: try .generate())
        let mine = root.appendingPathComponent(WebVault.siteID(for: "user-1").uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let file = mine.appendingPathComponent("tram.pdf")
        try Data("one".utf8).write(to: file)
        let model = WebModel(client: nil, vault: vault, downloads: root)
        await model.use(account: "user-1")
        model.remove(try #require(model.downloads.first))
        #expect(model.downloads.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

/// Stands in for the Reader, the way a real one is reached: through `ContentReceiver`.
private actor FakeReader: ContentReceiver {
    nonisolated let module = ModuleID.reader
    nonisolated let kinds: Set<ContentKind> = [.note, .file]
    private(set) var notes: [(title: String, body: String)] = []
    private(set) var files: [(data: Data, name: String)] = []
    var refuses = false
    private var kept: Set<UUID> = []

    func refuse() { refuses = true }
    func forget() { kept = [] }

    func attachable() -> [ContentRef] { [] }
    func current(_ ref: ContentRef) -> ContentRef? { kept.contains(ref.id) ? ref : nil }

    private func ref(_ kind: ContentKind, _ title: String) -> ContentRef {
        let id = UUID()
        kept.insert(id)
        return ContentRef(module: .reader, kind: kind, id: id, keyRef: .crk(objectID: id), preview: .init(title: title))
    }

    func receive(noteTitled title: String, body: String) throws -> ContentRef {
        if refuses { throw CancellationError() }
        notes.append((title, body))
        return ref(.note, title)
    }

    func receive(file data: Data, named filename: String) throws -> ContentRef {
        if refuses { throw CancellationError() }
        files.append((data, filename))
        return ref(.file, filename)
    }
}

@MainActor
@Suite(.serialized) struct WebReadableTests {
    private let html = """
    <html><head><title>Tram 28</title></head><body>
    <nav><ul><li>Home link</li></ul></nav>
    <article>
      <h1>Riding tram 28</h1>
      <p>The yellow tram climbs through Alfama, and the first car of the morning leaves Martim Moniz before the crowds arrive at the stops along the hill.</p>
      <p>Validate your card as you board, and hold on through the sharp turns near the cathedral, where the rails squeal and the driver rings the bell.</p>
      <form><p>Newsletter sign-up</p><input id="box" value="typed by the person"><textarea id="note">typed in a note</textarea></form>
      <p style="display:none">Hidden line</p>
    </article>
    <footer><p>Footer line</p></footer>
    </body></html>
    """

    private func loaded(_ html: String) async throws -> TotalityWeb.WebPage {
        let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: true, store: .nonPersistent()), isPrivate: true)
        page.webView.loadHTMLString(html, baseURL: URL(string: "https://lisbon.example/trams"))
        try await until { !page.webView.isLoading && page.webView.title?.isEmpty == false }
        return page
    }

    @Test("Saving keeps the article and drops navigation, forms, and hidden text")
    func cleans() async throws {
        let page = try await loaded(html)
        let text = try await page.readableText()
        #expect(text.body.hasPrefix("Riding tram 28\n\nThe yellow tram"))
        #expect(text.body.contains("Validate your card"))
        for dropped in ["Home link", "Newsletter", "Hidden line", "Footer line"] {
            #expect(!text.body.contains(dropped))
        }
    }

    @Test("Nothing typed into a page is read, even on a short page")
    func typedTextStays() async throws {
        let page = try await loaded(#"<html><head><title>Sign in</title></head><body><p>Hello</p><input id="box"><textarea id="note"></textarea></body></html>"#)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('box').value = 'secret one'; document.getElementById('note').value = 'secret two'; 1")
        let text = try await page.readableText()
        #expect(text.body == "Hello")
    }

    @Test("Text in an editable area isn't read, on a long page or a short one")
    func editableAreasStay() async throws {
        let filler = String(repeating: "The yellow tram climbs through Alfama before the crowds arrive. ", count: 5)
        for body in ["<p>\(filler)</p><p contenteditable>my draft</p>", "<p>Hello</p><div contenteditable>my draft</div>", "<div contenteditable><p>\(filler)</p><p>my draft</p></div>"] {
            let page = try await loaded("<html><head><title>Draft</title></head><body>\(body)</body></html>")
            #expect(try await !page.readableText().body.contains("my draft"))
        }
    }

    @Test("A page's own script can't see or change the reader")
    func pageCantInterfere() async throws {
        let page = try await loaded("""
        <html><head><title>Sly</title><script>
        Element.prototype.querySelectorAll = () => { throw new Error('caught') };
        Document.prototype.querySelector = () => { window.saw = true; return null };
        </script></head><body><p>Plain words</p></body></html>
        """)
        let text = try await page.readableText()
        #expect(text.body == "Plain words")
        #expect(try await page.webView.evaluateJavaScript("window.saw === undefined") as? Bool == true)
    }

    @Test("Save to Reader goes through the registry's receiver")
    func saves() async throws {
        let reader = FakeReader()
        let model = WebModel(client: nil, receiver: reader)
        var told = 0
        model.onSentToReader = { told += 1 }
        model.open(URL(string: "https://lisbon.example")!)
        let page = try #require(model.current.page)
        page.webView.loadHTMLString(html, baseURL: URL(string: "https://lisbon.example/trams"))
        try await until { !page.webView.isLoading && page.title == "Tram 28" }
        await model.saveToReader()
        let notes = await reader.notes
        #expect(notes.first?.title == "Tram 28")
        #expect(notes.first?.body.contains("yellow tram") == true)
        #expect(model.notice == "Saved to Reader.")
        #expect(told == 1)
    }

    @Test("A page with no text says so, and a refusal isn't called a save")
    func failures() async throws {
        let reader = FakeReader()
        let model = WebModel(client: nil, receiver: reader)
        model.open(URL(string: "https://lisbon.example")!)
        let page = try #require(model.current.page)
        page.webView.loadHTMLString("<html><head><title>Empty</title></head><body></body></html>", baseURL: nil)
        try await until { !page.webView.isLoading && page.title == "Empty" }
        await model.saveToReader()
        #expect(model.notice == "This page has no text to save.")
        page.webView.loadHTMLString("<html><head><title>Full</title></head><body><p>Words</p></body></html>", baseURL: nil)
        try await until { !page.webView.isLoading && page.title == "Full" }
        await reader.refuse()
        await model.saveToReader()
        #expect(model.notice == "This page wasn't saved.")
    }

    @Test func saveIsUnavailableWithoutAReceiverAndPrivateTabsKeepNothing() async throws {
        let missing = WebModel(client: nil)
        #expect(!missing.canSaveToReader)
        await missing.saveToReader()
        #expect(missing.notice == "The Reader isn't available right now.")

        let reader = FakeReader()
        let vault = WebVault(store: MemoryBlobStore(), rootKey: try .generate())
        let model = WebModel(client: nil, vault: vault, receiver: reader)
        await model.use(account: "user-1")
        model.openInPrivateTab(URL(string: "about:blank")!)
        let page = try #require(model.current.page)
        page.webView.loadHTMLString(html, baseURL: nil)
        try await until { !page.webView.isLoading && page.title == "Tram 28" }
        #expect(!model.canSaveToReader)
        await model.saveToReader()
        #expect(await reader.notes.isEmpty)
        #expect(model.history.isEmpty)
        #expect(model.savedTabs.tabs.isEmpty)
        #expect(try await model.pageForAsk(page.askID) == nil)
        #expect(try await model.pageForAsk(page.askID, inPrivateTab: true)?.body.contains("yellow tram") == true)
    }

    @Test func aSelectionCannotSaveOrReadANewDocumentInTheSameTab() async throws {
        let reader = FakeReader()
        let model = WebModel(client: nil, receiver: reader)
        model.open(URL(string: "about:blank")!)
        let tab = model.current
        let page = try #require(tab.page)
        page.webView.loadHTMLString(html, baseURL: nil)
        try await until { !page.webView.isLoading && page.title == "Tram 28" }
        let picked = page.askID
        #expect(try await model.pageForAsk(picked)?.body.contains("yellow tram") == true)
        model.newTab()
        await model.saveToReader(in: tab.id, document: picked)
        #expect(await reader.notes.isEmpty)
        #expect(try await model.pageForAsk(picked) == nil)
        model.select(tab)
        page.webView.loadHTMLString("<html><head><title>Changed</title></head><body><p>Other text.</p></body></html>", baseURL: nil)
        try await until { !page.webView.isLoading && page.title == "Changed" }
        await model.saveToReader(in: tab.id, document: picked)
        #expect(await reader.notes.isEmpty)
        #expect(try await model.pageForAsk(picked) == nil)
    }

    @Test("Find says whether the page has the words, and text size moves in steps")
    func tools() async throws {
        let page = try await loaded(html)
        #expect(await page.find("Alfama"))
        #expect(await !page.find("Porto"))
        page.zoom(in: true)
        #expect(page.webView.pageZoom == 1.1)
        page.zoom(in: false)
        page.zoom(in: false)
        #expect(page.webView.pageZoom == 0.9)
    }
}

/// Through a real page and a real server, because a rule that looks applied can still load too late.
@MainActor
@Suite(.serialized) final class WebLiveTests {
    private let folder: URL
    private let store: WKContentRuleListStore

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("web-blocking-test-\(UUID().uuidString)", isDirectory: true)
        store = WKContentRuleListStore(url: folder)!
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @Test("A tapped link to another site is loaded by us, so it can't open that site's app, and still counts as followed")
    func tappedLinkStays() async throws {
        let there = try LocalSite(pages: ["/b": ("text/html", "", "<title>There</title>b")])
        let port = try #require(try await there.url("/b").port)
        let here = try LocalSite(pages: ["/": ("text/html", "", #"<title>Here</title><a href="http://localhost:\#(port)/b">go</a>"#)])
        let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: true, store: .nonPersistent()), isPrivate: true)
        var followed = 0
        page.onFollow = { followed += 1 }
        page.load(try await here.url("/"))
        try await until { !page.isLoading && page.title == "Here" }
        _ = try await page.webView.evaluateJavaScript("document.querySelector('a').click(); 1")
        try await until { !page.isLoading && page.title == "There" }
        #expect(followed == 1)
        #expect(there.requested.filter { $0 == "/b" }.count == 1)
        #expect(page.siteName == "localhost")
        #expect(!page.isSecure)
        #expect(page.canGoBack)
    }

    @Test("Nothing typed goes anywhere before Go: matches come from this device")
    func typingStaysHere() async throws {
        let (client, host) = FakeGateway.client { _ in (200, resultsJSON(["a"])) }
        let site = try LocalSite(pages: ["/": ("text/html", "", "<title>Trams</title>")])
        let model = WebModel(client: client, vault: WebVault(store: MemoryBlobStore(), rootKey: try .generate()))
        await model.use(account: "user-1")
        let url = try await site.url("/")
        await model.addBookmark(title: "Lisbon trams", url: url)
        for typed in ["l", "li", "lis", "lisbon", "lisbon.example/secret"] { _ = model.suggestions(for: typed) }
        #expect(model.suggestions(for: "lisbon").map(\.url) == [url])
        #expect(model.current.showing == .start)
        #expect(FakeGateway.requests(to: host).isEmpty)
        #expect(site.requested.isEmpty)
    }

    @Test("A link from another part of the app opens in a private tab that leaves nothing")
    func fromALink() async throws {
        let model = WebModel(client: nil, vault: WebVault(store: MemoryBlobStore(), rootKey: try .generate()))
        await model.use(account: "user-1")
        let first = model.currentID
        for _ in 0..<2 {
            let visit = model.openInPrivateTab(try #require(URL(string: "about:blank")))
            #expect(model.isFromLink)
            #expect(model.current.isPrivate)
            #expect(model.savedTabs.tabs.isEmpty)
            model.end(visit)
            #expect(!model.isFromLink)
            #expect(model.tabs.count == 1)
            #expect(model.currentID == first)
        }
        #expect(model.history.isEmpty)
    }

    @Test("A tab's picture is sealed with the tab, older saves still open, and private tabs have none")
    func previews() throws {
        let old = #"{"tabs":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","url":"https://lisbon.example","title":"Trams"}]}"#
        var saved = try JSONDecoder().decode(WebSavedTabs.self, from: Data(old.utf8))
        #expect(saved.tabs.first?.preview == nil)
        saved.tabs[0].preview = Data([1, 2])
        #expect(try JSONDecoder().decode(WebSavedTabs.self, from: try JSONEncoder().encode(saved)) == saved)
        let model = WebModel(client: nil)
        model.newTab(isPrivate: true)
        model.open(try #require(URL(string: "about:blank")))
        #expect(model.current.page?.onPreview == nil)
    }

    @Test("Going to a tab from the start page drops the blank tab")
    func resume() throws {
        let model = WebModel(client: nil)
        model.open(try #require(URL(string: "about:blank")))
        let kept = model.current
        model.newTab()
        model.resume(kept)
        #expect(model.tabs.count == 1)
        #expect(model.currentID == kept.id)
    }

    @Test("An app's name in the leave card is ours, never the page's")
    func appNames() throws {
        #expect(TotalityWeb.WebPage.appName(for: try #require(URL(string: "tel:123"))) == "Phone")
        #expect(TotalityWeb.WebPage.appName(for: try #require(URL(string: "yourbank:login"))) == "another app")
    }

    private func blocked() async throws -> WKContentRuleList {
        let blocker = WebBlocker(store: store)
        await blocker.prepare(encoded: #"[{"trigger":{"url-filter":"tracker"},"action":{"type":"block"}}]"#, identifier: "live")
        return try #require(blocker.rules)
    }

    private let html = #"<html><head><title>Trams</title></head><body><img src="/tracker.png"><img src="/tram.png"></body></html>"#

    @Test("A blocked resource is never fetched, and turning a site off lets it through")
    func blocking() async throws {
        let site = try LocalSite(pages: ["/": ("text/html", "", html)])
        let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: true, store: .nonPersistent()), isPrivate: true)
        var off = false
        page.isUnblocked = { _ in off }
        page.rules = try await blocked()

        page.load(try await site.url("/"))
        try await until { !page.isLoading && page.title == "Trams" && site.requested.contains("/tram.png") }
        #expect(!site.requested.contains("/tracker.png"))

        off = true
        page.reload()
        try await until { site.requested.contains("/tracker.png") }
    }

    private func downloadModel(_ root: URL) async throws -> WebModel {
        let model = WebModel(client: nil, vault: WebVault(store: MemoryBlobStore(), rootKey: try .generate()), downloads: root)
        await model.use(account: "user-1")
        return model
    }

    private let file: (type: String, extra: String, body: String) = ("application/octet-stream", "Content-Disposition: attachment; filename=\"../../tram.bin\"\r\n", "tram timetable")

    @Test("A download asks first, then lands in the folder under a safe name")
    func download() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try LocalSite(pages: ["/file": file])
        let model = try await downloadModel(root)
        model.open(try await site.url("/file"))
        let page = try #require(model.current.page)
        try await until { page.dialog != nil }
        #expect(model.downloads.isEmpty)
        #expect(page.dialog?.message.hasSuffix("tram.bin?") == true)
        page.answer(try #require(page.dialog), true)
        try await until { model.downloads.first?.state == .finished }
        let done = try #require(model.downloads.first)
        // WebKit cleans the name before we see it, and `safeName` is checked on its own above.
        #expect(done.filename.hasSuffix("tram.bin"))
        #expect(!done.filename.contains("/"))
        #expect(try String(contentsOf: done.file, encoding: .utf8) == "tram timetable")
        #expect(done.file.path.hasPrefix(root.path) || done.file.standardizedFileURL.path.contains(root.lastPathComponent))
    }

    @Test("Saying no to a download writes nothing")
    func refusedDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = try LocalSite(pages: ["/file": file])
        let model = try await downloadModel(root)
        model.open(try await site.url("/file"))
        let page = try #require(model.current.page)
        try await until { page.dialog != nil }
        page.answer(try #require(page.dialog), false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.downloads.isEmpty)
        let written = FileManager.default.subpaths(atPath: root.path) ?? []
        #expect(!written.contains { $0.contains("tram") })
    }

    private func stalledPage() async throws -> (page: TotalityWeb.WebPage, shown: URL, stalled: URL, site: LocalSite) {
        let site = try LocalSite(pages: ["/": ("text/html", "", "<html><head><title>Sign in</title></head><body>Hi</body></html>")], silent: ["/stalled"])
        let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: false, store: .nonPersistent()), isPrivate: false)
        let shown = try await site.url("/")
        page.load(shown)
        try await until { !page.isLoading && page.title == "Sign in" }
        var other = try #require(URLComponents(url: try await site.url("/stalled"), resolvingAgainstBaseURL: false))
        other.host = "localhost"
        return (page, shown, try #require(other.url), site)
    }

    @Test("A site's name doesn't show until that site has answered")
    func addressWaitsForTheSite() async throws {
        let (page, shown, stalled, site) = try await stalledPage()
        _ = try await page.webView.evaluateJavaScript("location = '\(stalled.absoluteString)'; 1")
        try await until { site.requested.contains("/stalled") && page.webView.url == stalled }
        #expect(page.url == shown)

        // A dialog can't borrow the name either.
        Task { _ = try? await page.webView.evaluateJavaScript("alert('Enter your password'); 1") }
        try await until { page.dialog != nil }
        #expect(page.dialog?.site == shown.host())
        page.answer(try #require(page.dialog), true)
        page.stop()
    }

    @Test("Where the person asked to go shows at once, a page's dialog keeps its own name, and stopping goes back")
    func askedForAddressShows() async throws {
        let (page, shown, stalled, site) = try await stalledPage()
        page.load(stalled)
        #expect(page.url == stalled)
        try await until { site.requested.contains("/stalled") }
        #expect(page.url == stalled)
        Task { _ = try? await page.webView.evaluateJavaScript("alert('Enter your password'); 1") }
        try await until { page.dialog != nil }
        #expect(page.dialog?.site == shown.host())
        page.answer(try #require(page.dialog), true)
        page.stop()
        try await until { page.url == shown }
    }

    @Test("Changes inside a page still show, and a page that does load takes over")
    func addressFollowsThePage() async throws {
        let site = try LocalSite(pages: [
            "/": ("text/html", "", "<html><head><title>One</title></head><body>Hi</body></html>"),
            "/two": ("text/html", "", "<html><head><title>Two</title></head><body>Hi</body></html>"),
        ])
        let page = TotalityWeb.WebPage(configuration: TotalityWeb.WebPage.configuration(isPrivate: false, store: .nonPersistent()), isPrivate: false)
        page.load(try await site.url("/"))
        try await until { !page.isLoading && page.title == "One" }
        _ = try await page.webView.evaluateJavaScript("history.pushState({}, '', '/moved'); 1")
        try await until { page.url?.path() == "/moved" }
        _ = try await page.webView.evaluateJavaScript("location.hash = 'lower'; 1")
        try await until { page.url?.fragment() == "lower" }
        _ = try await page.webView.evaluateJavaScript("location = '/two'; 1")
        try await until { page.url?.path() == "/two" && page.title == "Two" }
    }

    private func downloaded(_ root: URL, receiver: (any ContentReceiver)? = nil) async throws -> (WebModel, TotalityWeb.WebDownload) {
        let site = try LocalSite(pages: ["/file": file])
        let model = WebModel(client: nil, vault: WebVault(store: MemoryBlobStore(), rootKey: try .generate()), downloads: root, receiver: receiver)
        await model.use(account: "user-1")
        model.open(try await site.url("/file"))
        let page = try #require(model.current.page)
        try await until { page.dialog != nil }
        page.answer(try #require(page.dialog), true)
        try await until { model.downloads.first?.state == .finished }
        return (model, try #require(model.downloads.first))
    }

    @Test("Open in Reader opens the document, and opening it again doesn't add a copy")
    func opensInReader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = FakeReader()
        let (model, download) = try await downloaded(root, receiver: reader)
        var opened: [ContentRef] = []
        model.onOpenInReader = { opened.append($0) }

        await model.openInReader(download)
        await model.openInReader(download)
        #expect(opened.count == 2)
        #expect(opened[0] == opened[1])
        #expect(await reader.files.count == 1)
        #expect(await reader.files.first?.data == Data("tram timetable".utf8))

        await reader.forget()
        await model.openInReader(download)
        #expect(await reader.files.count == 2)
        #expect(opened.last != opened.first)
    }

    @Test("A file the Reader refuses says so and goes nowhere")
    func readerRefuses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = FakeReader()
        await reader.refuse()
        let (model, download) = try await downloaded(root, receiver: reader)
        var opened = false
        model.onOpenInReader = { _ in opened = true }
        await model.openInReader(download)
        #expect(!opened)
        #expect(model.notice != nil)
    }

    @Test("The marker shows while a file comes in, and stays until its ending has been seen")
    func downloadMarker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let half: (type: String, extra: String, body: String) = ("application/octet-stream", "Content-Disposition: attachment; filename=\"tram.bin\"\r\n", String(repeating: "t", count: 4_000_000))
        let site = try LocalSite(pages: ["/half": half], partial: ["/half"])
        let model = try await downloadModel(root)
        #expect(!model.showsDownloadStatus)
        #expect(model.downloadProgress == nil)
        model.open(try await site.url("/half"))
        let page = try #require(model.current.page)
        try await until { page.dialog != nil }
        page.answer(try #require(page.dialog), true)
        try await until { (model.downloads.first?.received ?? 0) > 0 }
        let running = try #require(model.downloads.first)
        #expect(model.showsDownloadStatus)
        #expect(try #require(model.downloadProgress) > 0 && (model.downloadProgress ?? 1) < 1)
        #expect(running.total == 4_000_000)
        #expect(running.sizeText.contains(" of "))
        model.downloadsSeen()
        #expect(model.showsDownloadStatus)

        site.finish()
        try await until { running.state == .finished }
        #expect(model.downloadProgress == nil)
        #expect(model.showsDownloadStatus)
        model.downloadsSeen()
        #expect(!model.showsDownloadStatus)
    }

    @Test("Cancelling a running download takes the marker away")
    func cancelledDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let half: (type: String, extra: String, body: String) = ("application/octet-stream", "Content-Disposition: attachment; filename=\"tram.bin\"\r\n", String(repeating: "t", count: 4_000_000))
        let site = try LocalSite(pages: ["/half": half], partial: ["/half"])
        let model = try await downloadModel(root)
        model.open(try await site.url("/half"))
        let page = try #require(model.current.page)
        try await until { page.dialog != nil }
        page.answer(try #require(page.dialog), true)
        try await until { !model.downloads.isEmpty }
        model.remove(try #require(model.downloads.first))
        #expect(!model.showsDownloadStatus)
        #expect(model.downloadProgress == nil)
    }

    @Test("Downloads from an earlier launch don't raise the marker")
    func oldDownloadsAreQuiet() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = root.appendingPathComponent(WebVault.siteID(for: "user-1").uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: mine.appendingPathComponent("tram.pdf"))
        let model = try await downloadModel(root)
        #expect(model.downloads.count == 1)
        #expect(!model.showsDownloadStatus)
    }

    @Test("A page can't start a tab by itself, and a plain address shows as not secure")
    func popups() async throws {
        let html = #"<html><head><title>Popup</title><script>window.open('/other')</script></head><body>Hi</body></html>"#
        let site = try LocalSite(pages: ["/": ("text/html", "", html)])
        let model = try await downloadModel(FileManager.default.temporaryDirectory)
        model.open(try await site.url("/"))
        let page = try #require(model.current.page)
        try await until { !page.isLoading && page.title == "Popup" }
        #expect(model.tabs.count == 1)
        #expect(!page.isSecure)
    }
}

/// Keeps why a page was refused.
private final class RefusalRecorder: NSObject, WKNavigationDelegate {
    var error: (any Error)?

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        self.error = error
    }
}
