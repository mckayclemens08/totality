import Foundation
import SwiftUI
import Testing
@testable import TotalityCore

private struct Handler: ContentHandler {
    let module: ModuleID
    let kinds: Set<ContentKind>
}

private struct Receiver: ContentReceiver {
    let module: ModuleID
    let kinds: Set<ContentKind> = []

    private func ref() -> ContentRef {
        let id = UUID()
        return ContentRef(module: module, kind: .note, id: id, keyRef: .crk(objectID: id), preview: .init(title: "Lease"))
    }

    func attachable() async throws -> [ContentRef] { [] }
    func current(_ ref: ContentRef) async throws -> ContentRef? { ref }
    func receive(noteTitled title: String, body: String) async throws -> ContentRef { ref() }
    func receive(file data: Data, named filename: String) async throws -> ContentRef { ref() }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var now: Int { lock.withLock { value } }
}

private struct Refresher: ModuleRefresher {
    let module: ModuleID
    let kinds: Set<ContentKind> = []
    let count: Count
    func refreshAhead() async { count.add() }
}

@Suite("Module contracts")
struct ModuleTests {
    private func ref(_ kind: ContentKind) -> ContentRef {
        let id = UUID()
        return ContentRef(module: .reader, kind: kind, id: id, keyRef: .crk(objectID: id), preview: .init(title: "Lease"))
    }

    @Test func resolvesByKind() throws {
        let registry = try ModuleRegistry(handlers: [Handler(module: .reader, kinds: [.doc, .note])])
        #expect(registry.handler(for: ref(.doc))?.module == .reader)
        #expect(registry.handler(for: ref(.photo)) == nil)
        let mismatch = ContentRef(module: .contacts, kind: .note, id: UUID(), keyRef: .plain, preview: .init(title: "Trail map"))
        #expect(registry.handler(for: mismatch) == nil)
    }

    @Test("A module never receives from itself, and one with no receiver gets nil")
    func receivers() throws {
        let registry = try ModuleRegistry(handlers: [Receiver(module: .reader), Handler(module: .web, kinds: [])])
        #expect(registry.receiver(for: .web)?.module == .reader)
        #expect(registry.receiver(for: .reader) == nil)
    }

    @Test("One module's own content comes from that module alone, so @ never offers a contact as a doc")
    func ownProvider() throws {
        let registry = try ModuleRegistry(handlers: [
            Receiver(module: .contacts), Receiver(module: .reader), Receiver(module: .tasks), Handler(module: .web, kinds: []),
        ])
        #expect([ModuleID.reader, .tasks].compactMap { registry.provider(of: $0)?.module } == [.reader, .tasks])
        #expect(registry.provider(of: .web) == nil)
        #expect(registry.provider(of: .photos) == nil)
        #expect(registry.providers(for: .reader).map(\.module) == [.contacts, .tasks])
    }

    @Test("Only modules that refresh ahead are asked to")
    func refreshers() async throws {
        let count = Count()
        let registry = try ModuleRegistry(handlers: [Refresher(module: .mail, count: count), Handler(module: .web, kinds: [])])
        #expect(registry.refreshers.map(\.module) == [.mail])
        for refresher in registry.refreshers { await refresher.refreshAhead() }
        #expect(count.now == 1)
    }

    @Test("The app's refresh runs every refresher, and one asked for meanwhile waits for it")
    @MainActor func appRefreshCoalesces() async throws {
        let count = Count()
        let refresh = AppRefresh()
        await refresh.refresh()
        #expect(count.now == 0)
        refresh.registry = try ModuleRegistry(handlers: [Refresher(module: .mail, count: count), Refresher(module: .calendar, count: count)])
        async let first: Void = refresh.refresh()
        async let second: Void = refresh.refresh()
        _ = await (first, second)
        #expect(count.now <= 4)
        #expect(count.now >= 2)
        await refresh.refresh(force: true)
        #expect(count.now >= 4)
    }

    @Test("A module due on this beat goes now, though the beat is never exact")
    @MainActor func refreshBeat() {
        let start = ContinuousClock.now
        #expect(AppRefresh.isDue(last: nil, now: start, every: .seconds(60)))
        #expect(AppRefresh.isDue(last: start, now: start + .seconds(59.9), every: .seconds(60)))
        #expect(!AppRefresh.isDue(last: start, now: start + .seconds(240), every: .seconds(300)))
    }

    @Test("A refresh begun for one account stops when another's content opens, and marks nothing of theirs done")
    @MainActor func refreshStopsAtAccountChange() async throws {
        let count = Count()
        let refresh = AppRefresh()
        let theirs = try ModuleRegistry(handlers: [Refresher(module: .mail, count: count)])
        refresh.registry = try ModuleRegistry(handlers: [
            Switching { refresh.registry = theirs }, Refresher(module: .tasks, count: count),
        ])
        await refresh.refresh()
        #expect(count.now == 0)
        await refresh.refresh()
        #expect(count.now == 1)
    }

    @Test("A post decrypted once is known again only in its room, from its sender")
    func sharedPostCache() {
        let cache = SharedPostCache()
        let post = SharedPostCache.Post(sender: "@mira:a", type: "app.totality.task", body: "Pack the rope")
        cache.keep(post, event: "$1", in: "!one")
        #expect(cache.post("$1", in: "!one", from: "@mira:a") == post)
        #expect(cache.post("$1", in: "!one", from: "@sam:a") == nil)
        #expect(cache.post("$1", in: "!two", from: "@mira:a") == nil)
        #expect(SharedPostCache().post("$1", in: "!one", from: "@mira:a") == nil, "another session starts empty")
    }

    @Test func rejectsTwoHandlersForOneModuleOrKind() {
        #expect(throws: ModuleRegistryError.duplicateModule(.reader)) {
            try ModuleRegistry(handlers: [Handler(module: .reader, kinds: []), Handler(module: .reader, kinds: [])])
        }
        #expect(throws: ModuleRegistryError.duplicateKind(.doc)) {
            try ModuleRegistry(handlers: [Handler(module: .reader, kinds: [.doc]), Handler(module: .photos, kinds: [.doc])])
        }
    }

    @Test("Key references round-trip through the database format", arguments: [
        KeyRef.plain,
        .crk(objectID: UUID()),
        .room(roomID: "!abc:totality.test", eventID: "$event:one"),
    ])
    func keyRefRoundTrip(ref: KeyRef) throws {
        #expect(KeyRef(rawValue: ref.rawValue) == ref)
        let encoded = try JSONEncoder().encode(ref)
        #expect(try JSONDecoder().decode(KeyRef.self, from: encoded) == ref)
    }

    @Test("Unknown or malformed key references are refused", arguments: ["", "plain", "plain:x", "crk:not-a-uuid", "mxroom:nothing", "server:1"])
    func keyRefRejects(text: String) {
        #expect(KeyRef(rawValue: text) == nil)
    }

    @Test func kindsMatchTheDatabaseEnum() {
        #expect(ContentKind.aiMemory.rawValue == "ai_memory")
        #expect(ContentKind.mailKeys.rawValue == "mail_keys")
        #expect(ContentKind.mailOutside.rawValue == "mail_outside")
        #expect(ContentKind.photoAlbum.rawValue == "photo_album")
        #expect(ContentKind.readerDrive.rawValue == "reader_drive")
        #expect(ContentKind.readerPlaces.rawValue == "reader_places")
        #expect(ContentKind.task.rawValue == "task")
        #expect(ContentKind.taskList.rawValue == "task_list")
        #expect(ContentKind.allCases.filter { $0 != .newsArticle }.count == 38)
        #expect(ContentKind.hikeTrail.rawValue == "hike_trail")
        #expect(ContentKind.hikeGroups.rawValue == "hike_groups")
        #expect(ContentKind.hikeTemplate.rawValue == "hike_template")
        #expect(ContentKind.docVersion.rawValue == "doc_version")
        #expect(ContentKind.docVersions.rawValue == "doc_versions")
        #expect(ContentKind.calendarAlerts.rawValue == "calendar_alerts")
        #expect(ContentKind.clockAlarms.rawValue == "clock_alarms")
        #expect(ContentKind.callLog.rawValue == "call_log")
        #expect(ContentKind.newsLibrary.rawValue == "news_library")
        #expect(ContentKind.dbRules.rawValue == "db_rules")
        #expect(ContentKind.newsArticle.rawValue == "news_article")
        #expect(ContentKind.homeLayout.rawValue == "home_layout")
        #expect(ContentKind.weatherPlaces.rawValue == "weather_places")
        #expect(ContentKind.clockItems.rawValue == "clock_items")
        #expect(ContentKind.contact.rawValue == "contact")
        #expect(ContentKind.hike.rawValue == "hike")
        #expect(ContentKind.musicCatalog.rawValue == "music_catalog")
    }

    @Test func contentRefSurvivesEncoding() throws {
        let original = ref(.doc)
        #expect(try JSONDecoder().decode(ContentRef.self, from: JSONEncoder().encode(original)) == original)
    }

    private struct FakeDocHost: GroupDocHosting {
        let docKind: GroupDocKind

        func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
            GroupDocPreview(docID: nil, title: docKind == .reader ? "Studio handbook" : "Launch checklist",
                            isComplete: true, isClosed: false, hasUnreadable: false)
        }

        func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] { [] }

        func initialPayloads(for attachment: GroupDocAttachment) async throws -> (docID: UUID, payloads: [String]) {
            (UUID(), [])
        }

        func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
            (UUID(), [])
        }

        @MainActor
        func view(
            room: String, accessLevel: Int, replay: GroupDocReplay,
            postMutation: @escaping GroupDocEventPoster, postComment: @escaping GroupDocCommentPoster
        ) -> AnyView {
            AnyView(EmptyView())
        }
    }

    @Test func groupDocHostingRegistersByKindAndRejectsDuplicates() throws {
        let readerHost = FakeDocHost(docKind: .reader)
        let listHost = FakeDocHost(docKind: .list)
        let registry = try ModuleRegistry(handlers: [], groupDocHosts: [readerHost, listHost])
        #expect(registry.groupDocHost(for: .reader)?.docKind == .reader)
        #expect(registry.groupDocHost(for: .list)?.docKind == .list)
        #expect(throws: ModuleRegistryError.duplicateGroupDocKind(.reader)) {
            try ModuleRegistry(handlers: [], groupDocHosts: [readerHost, FakeDocHost(docKind: .reader)])
        }
    }
}

/// Another account's content opens while this module refreshes.
private struct Switching: ModuleRefresher {
    let module = ModuleID.calendar
    let kinds: Set<ContentKind> = []
    let change: @MainActor @Sendable () -> Void
    init(_ change: @escaping @MainActor @Sendable () -> Void) { self.change = change }
    func refreshAhead() async { await change() }
}
