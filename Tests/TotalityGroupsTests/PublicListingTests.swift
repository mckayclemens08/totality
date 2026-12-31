import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
import UniformTypeIdentifiers
@testable import TotalityGroups

/// The listings beside the fake pages. What an outsider sees is `cards`.
actor FakeListings {
    var listed: [UUID: GroupListing] = [:]
    var listingOnly: Set<UUID> = []
    var offline = false

    func setOffline(_ value: Bool) { offline = value }
    func made(_ page: UUID) { listingOnly.insert(page) }
    func articlesOn(_ page: UUID) { listingOnly.remove(page) }
    func set(_ page: UUID, _ listing: GroupListing?) { listed[page] = listing }
    func reach() throws { if offline { throw GroupPageError.offline } }
}

/// The server as one account sees it, with public groups.
struct ListingPages: GroupListingService {
    let pages: FakePages
    let store: FakeListings

    func create(name: String, binding: String) async throws -> UUID { try await pages.create(name: name, binding: binding) }
    func rename(_ page: UUID, to name: String) async throws { try await pages.rename(page, to: name) }
    func setPublisher(_ handle: String, _ may: Bool, on page: UUID) async throws { try await pages.setPublisher(handle, may, on: page) }
    func publishers(of page: UUID) async throws -> [String] { try await pages.publishers(of: page) }
    func status(of ids: [UUID]) async throws -> [UUID: GroupPageStatus] {
        try await store.reach()
        var found = try await pages.status(of: ids)
        for id in found.keys where await store.listingOnly.contains(id) { found[id]?.articlesOn = false }
        return found
    }
    func articles(of page: UUID) async throws -> [GroupPageArticle] { try await pages.articles(of: page) }
    func takeDown(_ article: UUID, from page: UUID) async throws { try await pages.takeDown(article, from: page) }
    func turnOff(_ page: UUID) async throws {
        await store.set(page, nil)
        try await pages.turnOff(page)
    }
    func turnOffArticles(_ page: UUID) async throws {
        if await store.listed[page] != nil { await store.made(page) } else { try await pages.turnOff(page) }
    }
    func offer(_ page: UUID, to handle: String, binding: String) async throws { try await pages.offer(page, to: handle, binding: binding) }
    func accept(_ page: UUID, binding: String) async throws { try await pages.accept(page, binding: binding) }
    func close(_ page: UUID, binding: String) async throws -> Bool {
        await store.set(page, nil)
        return try await pages.close(page, binding: binding)
    }
    func standing(of article: UUID) async throws -> ArticleStanding? { nil }

    func listingPage(name: String, binding: String) async throws -> UUID {
        let page = try await pages.create(name: name, binding: binding)
        await store.made(page)
        return page
    }
    func turnOnArticles(_ page: UUID) async throws { await store.articlesOn(page) }
    func listing(of page: UUID?) async throws -> GroupListing? {
        try await store.reach()
        guard let page else { return nil }
        return await store.listed[page]
    }
    func setListing(_ page: UUID, binding: String, description: String, memberCount: Int?,
                    picture: ListingChange<Data>, link: ListingChange<String>, updateOnly: Bool) async throws {
        try await store.reach()
        var listing = await store.listed[page]
        if listing == nil { if updateOnly { return }; listing = GroupListing() }
        listing?.description = description
        listing?.memberCount = memberCount
        if case .set(let data) = picture { listing?.picture = data }
        if case .set(let text) = link { listing?.inviteLink = text }
        await store.set(page, listing)
    }
    func removeListing(_ page: UUID) async throws {
        try await store.reach()
        await store.set(page, nil)
        if await store.listingOnly.contains(page) { try await pages.turnOff(page) }
    }
}

private actor Directory: PublicGroupDirectory {
    var asked: [String] = []
    func searchPublicGroups(_ query: String) async throws -> [PublicGroupCard] { asked.append(query); return [] }
    func blockPublicGroup(_ id: UUID) async throws {}
    func reportPublicGroup(_ id: UUID, reason: String) async throws {}
}

private extension Crew {
    @discardableResult
    func open(_ name: String, _ server: FakePagesServer, _ store: FakeListings) async -> GroupsModel {
        let model = phone(name)
        model.groupPages = ListingPages(pages: FakePages(server: server, me: name), store: store)
        model.copyDelay = .zero
        for _ in 0..<2 {
            await model.load()
            await model.docLevelsTask?.value
            await model.poolTopUpTask?.value
        }
        await model.settlePages()
        return model
    }
}

@Suite("Public groups")
struct PublicListingTests {
    @Test @MainActor func onListsFourThingsAndOffLeavesNothingEvenAfterBeingOffline() async throws {
        let crew = try await Crew()
        let server = FakePagesServer(), store = FakeListings()
        let owner = await crew.open("mckay", server, store)
        let group = try crew.group("mckay")
        #expect(await owner.publicState(of: group)?.listing == nil)
        #expect(await owner.turnOnPublic(group))
        let page = try #require(try crew.group("mckay").articlesPage)
        let listing = try #require(await store.listed[page])
        #expect(listing.memberCount == group.members.filter { !$0.isInvited }.count)
        #expect(listing.picture == nil && listing.inviteLink == nil)
        // A page made to be found doesn't turn Articles on.
        await owner.loadArticles(in: group)
        #expect(owner.articlePages[group.room]?.phase == .off)
        #expect(!(await owner.setPublicLink("https://example.com/x", of: group)))

        await store.setOffline(true)
        #expect(!(await owner.turnOffPublic(try crew.group("mckay"))))
        #expect(owner.unlisting == [page.uuidString])
        #expect(await owner.publicState(of: try crew.group("mckay"))?.isWaitingToTurnOff == true)
        await store.setOffline(false)
        await owner.settleListings()
        #expect(await store.listed.isEmpty)
        #expect(owner.unlisting.isEmpty)
    }

    @Test @MainActor func someoneWhoCantIsNotShownTheSwitch() async throws {
        let crew = try await Crew()
        let server = FakePagesServer(), store = FakeListings()
        _ = await crew.open("mckay", server, store)
        let dana = await crew.open("dana", server, store)
        #expect(await dana.publicState(of: try crew.group("dana")) == nil)
        #expect(!(await dana.turnOnPublic(try crew.group("dana"))))
        #expect(await store.listed.isEmpty)
    }

    @Test func thePictureCopyCarriesNoPlace() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try #require(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let out = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(canvas.makeImage()), [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 40.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(writer))
        let small = try #require(PublicPicture.stripped(out as Data))
        let read = try #require(CGImageSourceCreateWithData(small as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect((properties[kCGImagePropertyPixelWidth] as? Int ?? 0) <= PublicPicture.side)
        #expect(small.count <= PublicPicture.maximumBytes)
    }

    @Test @MainActor func searchSendsNoWords() async throws {
        let directory = Directory()
        PublicGroupsRouter.shared.directory = directory
        defer { PublicGroupsRouter.shared.directory = nil }
        #expect(try await PublicGroupsSearcher().search("ab").isEmpty)
        let hit = try #require(try await PublicGroupsSearcher().search(" trail ").first)
        #expect(PublicGroupsSearcher.query(from: hit.itemID) == "trail")
        #expect(await directory.asked == [""])
    }
}
