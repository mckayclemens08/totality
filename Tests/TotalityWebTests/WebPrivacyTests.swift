import Foundation
import Testing
import TotalityCore
@testable import TotalityWeb

@Suite("Web privacy, downloads and bookmarks")
@MainActor
struct WebPrivacyTests {
    private let trams = URL(string: "https://lisbon.example/trams")!
    private let food = URL(string: "https://lisbon.example/pasteis")!
    private let picture = Data(repeating: 7, count: 100)

    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    private func loaded(_ store: MemoryBlobStore = MemoryBlobStore(), key: ContentRootKey? = nil, clock: Clock = Clock()) async throws -> (WebModel, WebVault) {
        let vault = WebVault(store: store, rootKey: try key ?? .generate())
        let model = WebModel(client: nil, vault: vault, now: { clock.now })
        model.eraseSiteData = { _ in }
        await model.use(account: "user-1")
        return (model, vault)
    }

    private func visit(_ url: URL, in model: WebModel, picture: Data?) {
        model.open(url)
        model.current.page?.onVisit?(url, "Page")
        if let picture { model.current.page?.onPreview?(picture) }
    }

    private func until(_ check: () async throws -> Bool) async throws {
        for _ in 0..<300 {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }

    @Test("Tab pictures stay sealed on this device, small, and never in a synced record")
    func previewsSealed() async throws {
        let store = MemoryBlobStore()
        let (model, vault) = try await loaded(store)
        visit(trams, in: model, picture: Data(repeating: 1, count: WebModel.previewLimit + 1))
        #expect(model.current.preview == nil)
        model.current.page?.onPreview?(picture)
        try await until { try await vault.savedTabs(for: "user-1").tabs.first?.preview == picture }
        #expect(try await vault.sealedObjectIDs().isEmpty)
        for name in try store.names() {
            #expect(try store.read(name)?.range(of: picture.base64EncodedData()) == nil)
        }
    }

    @Test("A private tab has no picture")
    func privatePreview() async throws {
        let (model, _) = try await loaded()
        model.newTab(isPrivate: true)
        model.open(trams)
        #expect(model.current.page?.onPreview == nil)
    }

    @Test("Closing a tab takes its picture off the device")
    func previewClosed() async throws {
        let (model, vault) = try await loaded()
        visit(trams, in: model, picture: picture)
        try await until { try await vault.savedTabs(for: "user-1").tabs.first?.preview != nil }
        model.close(model.current)
        try await until { try await vault.savedTabs(for: "user-1").tabs.isEmpty }
    }

    @Test("Clearing takes history, site data and pictures from that stretch only")
    func clearingByTime() async throws {
        let clock = Clock()
        let (model, vault) = try await loaded(clock: clock)
        nonisolated(unsafe) var erasedSince: [Date] = []
        model.eraseSiteData = { erasedSince.append($0) }
        visit(trams, in: model, picture: picture)
        clock.now += 2 * 60 * 60
        model.newTab()
        visit(food, in: model, picture: picture)
        #expect(await model.clearBrowsing(.lastHour))
        #expect(erasedSince == [clock.now.addingTimeInterval(-60 * 60)])
        #expect(model.history.map(\.url) == [trams])
        #expect(model.tabs.map { $0.preview != nil } == [true, false])
        try await until { try await vault.savedTabs(for: "user-1").tabs.map { $0.preview != nil } == [true, false] }
        #expect(await model.clearBrowsing(.everything))
        #expect(erasedSince.last == .distantPast)
        #expect(model.history.isEmpty)
        #expect(model.tabs.allSatisfy { $0.preview == nil })
    }

    @Test("Clear history and sign out both drop the pictures")
    func previewsCleared() async throws {
        let (model, _) = try await loaded()
        visit(trams, in: model, picture: picture)
        model.clearHistory(.everything)
        #expect(model.current.preview == nil)
        model.current.page?.onPreview?(picture)
        #expect(await model.clearSiteData())
        #expect(model.current.preview == nil)
    }

    @Test("Today starts at midnight")
    func today() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 86_400 * 10 + 500)
        #expect(WebClearing.today.cutoff(from: now, calendar: calendar) == Date(timeIntervalSince1970: 86_400 * 10))
        #expect(WebClearing.everything.cutoff(from: now) == nil)
    }

    @Test("A site's answer is kept for that site, comes back after a restart and can be taken back")
    func permissions() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let (model, vault) = try await loaded(store, key: key)
        #expect(model.permission([.camera], for: "https://meet.example") == nil)
        model.remember(true, [.camera], for: "https://meet.example")
        #expect(model.permission([.camera], for: "https://meet.example") == true)
        #expect(model.permission([.camera, .microphone], for: "https://meet.example") == nil)
        #expect(model.permission([.camera], for: "https://other.example") == nil)
        #expect(model.permission([.location], for: "https://meet.example") == nil)
        try await until { try await vault.settings(for: "user-1").permissions != nil }
        let (again, _) = try await loaded(store, key: key)
        #expect(again.sitePermissions.map(\.site) == ["https://meet.example"])
        again.forget(again.sitePermissions[0])
        #expect(again.permission([.camera], for: "https://meet.example") == nil)
        #expect(again.sitePermissions.isEmpty)
    }

    @Test("A site asks once, and a private tab keeps no answer")
    func asking() async throws {
        let (model, _) = try await loaded()
        for isPrivate in [false, true] {
            model.newTab(isPrivate: isPrivate)
            model.open(trams)
            let page = try #require(model.current.page)
            let ask = try #require(page.onPermission)
            let site = "https://site-\(isPrivate).example"
            async let answer = ask(site, [.microphone])
            try await until { page.dialog != nil }
            page.answer(try #require(page.dialog), true)
            let allowed = await answer
            #expect(allowed)
            #expect(model.permission([.microphone], for: site) == (isPrivate ? nil : true))
        }
    }

    @Test("A frame from elsewhere is its own site")
    func frameSite() {
        #expect(WebPage.permissionSite(scheme: "https", host: "a.example", port: 0, page: URL(string: "https://a.example/x")) == "https://a.example")
        #expect(WebPage.permissionSite(scheme: "https", host: "ads.example", port: 0, page: trams) == "https://ads.example on lisbon.example")
    }

    @Test("The switch for every site turns blocking off and leaves each site's own setting")
    func blockingSwitch() async throws {
        let (model, _) = try await loaded()
        model.setBlocking(false, for: "lisbon.example")
        model.setBlocking(false)
        #expect(!model.isBlocking(URL(string: "https://other.example")))
        model.setBlocking(true)
        #expect(model.isBlocking(URL(string: "https://other.example")))
        #expect(!model.isBlocking(trams))
    }

    @Test("Nothing downloads without a yes", arguments: [true, false])
    func asksFirst(agreed: Bool) async throws {
        let page = WebPage(configuration: WebPage.configuration(isPrivate: true, store: .nonPersistent()), isPrivate: true)
        async let answer = page.agreesToDownload("map.pdf")
        try await until { page.dialog != nil }
        #expect(page.dialog?.message == "Download this .pdf file, map.pdf?")
        page.answer(try #require(page.dialog), agreed)
        let got = await answer
        #expect(got == agreed)
    }

    @Test("A name can't leave the folder or push its type out of sight")
    func names() {
        #expect(WebDownloadFolder.safeName("../../etc/passwd") == "passwd")
        #expect(WebDownloadFolder.safeName("..\\..\\a.txt") == "a.txt")
        #expect(WebDownloadFolder.safeName("invoice\u{202E}fdp.exe") == "invoicefdp.exe")
        let padded = WebDownloadFolder.safeName("invoice.pdf" + String(repeating: " ", count: 200) + ".mobileconfig")
        #expect(padded == "invoice.pdf .mobileconfig")
        let long = WebDownloadFolder.safeName("invoice.pdf" + String(repeating: "_", count: 200) + ".mobileconfig")
        #expect(long.hasSuffix(".mobileconfig") && long.count == WebDownloadFolder.nameLimit)
    }

    @Test("A file arrives out of sight, and what never finished is removed")
    func partials() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("web-media-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = WebDownloadFolder(directory: root)
        let file = try folder.destination(for: "map.pdf")
        let partial = try folder.partial(for: file)
        try Data("half".utf8).write(to: partial)
        #expect(folder.existing().isEmpty)
        #expect(try folder.destination(for: "map.pdf", taken: ["map.pdf"]).lastPathComponent == "map 2.pdf")
        folder.discardPartials()
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("Saving a page twice keeps one bookmark")
    func duplicate() async throws {
        let (model, _) = try await loaded()
        let first = await model.addBookmark(title: "Trams", url: trams)
        let second = await model.addBookmark(title: "Again", url: trams)
        #expect(first?.id == second?.id)
        #expect(model.bookmarks.count == 1)
    }

    @Test("A bookmark's name, address and folder change, but not onto another's address")
    func editing() async throws {
        let (model, _) = try await loaded()
        await model.addBookmark(title: "Food", url: food)
        let trip = try #require(await model.addBookmark(title: "Trams", url: trams))
        #expect(await model.edit(trip, title: "Trams", address: food.absoluteString, folder: "") == false)
        #expect(await model.edit(trip, title: "Trams", address: "two words", folder: "") == false)
        #expect(await model.edit(trip, title: "Tram 28", address: "lisbon.example/28", folder: " Trip "))
        let changed = try #require(model.bookmarks.first { $0.id == trip.id })
        #expect(changed.title == "Tram 28" && changed.url.path() == "/28" && changed.folder == "Trip")
        await model.move(model.bookmarks, to: "Lisbon")
        #expect(model.bookmarks.map(\.folder) == ["Lisbon", "Lisbon"])
    }

    @Test("Deleting several can be undone, and otherwise happens")
    func removing() async throws {
        let (model, vault) = try await loaded()
        await model.addBookmark(title: "Food", url: food)
        await model.addBookmark(title: "Trams", url: trams)
        await model.removeWithUndo(model.bookmarks)
        #expect(model.bookmarks.isEmpty)
        #expect(try await vault.bookmarks().count == 2)
        model.undoRemoval()
        #expect(model.bookmarks.count == 2)
        await model.removeWithUndo(model.bookmarks)
        await model.commitRemoval()
        #expect(try await vault.bookmarks().isEmpty)
        #expect(model.removing.isEmpty)
    }

    @Test("A second deletion keeps the first one's Undo")
    func removingTwice() async throws {
        let (model, vault) = try await loaded()
        await model.addBookmark(title: "Food", url: food)
        await model.addBookmark(title: "Trams", url: trams)
        await model.removeWithUndo([try #require(model.bookmark(for: food))])
        await model.removeWithUndo([try #require(model.bookmark(for: trams))])
        #expect(model.bookmarks.isEmpty)
        #expect(try await vault.bookmarks().count == 2, "nothing is gone while the bar is up")
        model.undoRemoval()
        #expect(model.bookmarks.count == 2)
    }
}
