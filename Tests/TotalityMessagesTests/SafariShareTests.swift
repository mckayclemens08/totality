import Foundation
import Testing
@testable import TotalityCore
@testable import TotalityMessages

private final class ShareKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func load(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

private final class FakePoster: SharePosting, @unchecked Sendable {
    var allowed = true
    var fails = false
    var posts: [(note: String, link: URL, room: String)] = []
    func canPost(in room: String) async throws -> Bool { allowed }
    func post(note: String, link: URL, in room: String) async throws {
        if !allowed { throw SharePostingError.noAccess }
        if fails { throw MessagesError.offline }
        posts.append((note, link, room))
    }
}

@MainActor @Suite struct SafariShareTests {
    let chat = ShareChannel(room: "!chat:x", group: "Boulder crew", name: "chat", members: 8)
    let weekends = ShareChannel(room: "!weekends:x", group: "Boulder crew", name: "weekends", members: 5)
    let general = ShareChannel(room: "!general:x", group: "Studio North", name: "general", members: 12)
    let page = SharedPage(url: URL(string: "https://fieldnotes.example/flatirons"), title: "A winter walk in the Flatirons", selection: nil)

    func handoff() throws -> ShareHandoff {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("safari-\(UUID().uuidString)")
        let handoff = ShareHandoff(folder: folder, keys: ShareKeys())
        try handoff.writeDirectory(ShareDirectory(account: "a1", channels: [general, weekends, chat]))
        return handoff
    }

    @Test("Channels are listed by group, and search narrows them")
    func listing() throws {
        let model = SafariShareModel(page: page, account: "a1", handoff: try handoff(), poster: FakePoster())
        #expect(model.shown.map(\.group) == ["Boulder crew", "Studio North"])
        #expect(model.shown.first?.channels.map(\.name) == ["chat", "weekends"])
        model.query = "week"
        #expect(model.shown.flatMap(\.channels).map(\.name) == ["weekends"])
    }

    @Test("Nothing posts until Post: preview checks access, then the note and link go to the chosen channel")
    func approveThenPost() async throws {
        let poster = FakePoster()
        let model = SafariShareModel(page: page, account: "a1", handoff: try handoff(), poster: poster)
        model.chosen = chat
        await model.preview()
        #expect(model.step == .approve(chat))
        #expect(poster.posts.isEmpty)
        model.note = "  Let’s try this route on Saturday. "
        await model.post()
        #expect(poster.posts.count == 1)
        #expect(poster.posts.first?.note == "Let’s try this route on Saturday.")
        #expect(poster.posts.first?.room == "!chat:x")
        #expect(model.step == .finished("Posted to #chat"))
    }

    @Test("Losing access keeps the draft and offers another channel; a failed send says so and stays")
    func accessLostAndFailure() async throws {
        let poster = FakePoster()
        let model = SafariShareModel(page: page, account: "a1", handoff: try handoff(), poster: poster)
        model.chosen = chat
        await model.preview()
        model.note = "Saturday?"
        poster.allowed = false
        await model.post()
        #expect(model.step == .accessLost(chat))
        #expect(model.note == "Saturday?")
        model.changeChannel()
        #expect(model.step == .channels)
        poster.allowed = true
        model.chosen = weekends
        await model.preview()
        poster.fails = true
        await model.post()
        #expect(model.step == .approve(weekends))
        #expect(model.problem != nil)
    }

    @Test("Save to Reader seals the page for this account, and nothing is posted")
    func saveToReader() throws {
        let handoff = try handoff()
        let poster = FakePoster()
        let model = SafariShareModel(page: SharedPage(url: page.url, title: page.title, selection: "Start at Chautauqua"),
                                     account: "a1", handoff: handoff, poster: poster)
        model.saveToReader()
        #expect(model.step == .finished("Saved for Reader"))
        let saved = handoff.pendingLinks(account: "a1")
        #expect(saved.map(\.title) == [page.title])
        #expect(saved.first?.selection == "Start at Chautauqua")
        #expect(poster.posts.isEmpty)
    }

    @Test("No link and no words: nothing to share. Signed out: no channels")
    func emptyStates() throws {
        let none = SafariShareModel(page: SharedPage(url: nil, title: "", selection: "  "), account: "a1", handoff: try handoff(), poster: nil)
        #expect(none.step == .noLink)
        let signedOut = SafariShareModel(page: page, account: nil, handoff: try handoff(), poster: nil)
        #expect(!signedOut.isSignedIn)
        #expect(signedOut.channels.isEmpty)
        let otherAccount = SafariShareModel(page: page, account: "a2", handoff: try handoff(), poster: nil)
        #expect(otherAccount.channels.isEmpty)
    }
}

@MainActor @Suite struct SafariShareReviewTests {
    @Test("An out-of-date channel says to open Totality, and Change channel is always there")
    func outOfDate() async throws {
        final class Stale: SharePosting, @unchecked Sendable {
            func canPost(in room: String) async throws -> Bool { throw SharePostingError.outOfDate }
            func post(note: String, link: URL, in room: String) async throws { throw SharePostingError.outOfDate }
        }
        let channel = ShareChannel(room: "!chat:x", group: "Boulder crew", name: "chat", members: 8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("safari-\(UUID().uuidString)")
        let handoff = ShareHandoff(folder: folder, keys: ShareKeys())
        try handoff.writeDirectory(ShareDirectory(account: "a1", channels: [channel]))
        let model = SafariShareModel(page: SharedPage(url: URL(string: "https://example.com"), title: "Page", selection: nil),
                                     account: "a1", handoff: handoff, poster: Stale())
        model.chosen = channel
        await model.preview()
        #expect(model.checking == .outOfDate)
        model.changeChannel()
        #expect(model.checking == .idle)
        #expect(model.step == .channels)
    }

    @Test("A link Reader can't open is deleted; links for another account stay")
    func prune() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("safari-\(UUID().uuidString)")
        let handoff = ShareHandoff(folder: folder, keys: ShareKeys())
        try handoff.enqueue(SharedLink(account: "a2", url: nil, title: "Theirs", selection: "words"))
        try Data("garbage".utf8).write(to: folder.appendingPathComponent(UUID().uuidString.lowercased() + ".link"))
        handoff.pruneUnreadable()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".link") }
        #expect(names.count == 1)
        #expect(handoff.pendingLinks(account: "a2").map(\.title) == ["Theirs"])
    }
}
