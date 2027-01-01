import Foundation
import Testing
import TotalityCore
@testable import TotalityPhotos

@Suite(ScratchFolder()) struct AlbumSummaryTests {
    @Test func summariesMatchTheVisibleCollections() {
        let album = UUID()
        let items = (0..<100).map { index in
            var details = PhotoDetails(id: UUID(), owner: "mira", original: UUID(), thumbnail: UUID(),
                                       added: Date(), taken: nil, width: 1, height: 1, type: "public.jpeg", byteCount: 1)
            details.albums = [album, album]
            details.isFavourite = index.isMultiple(of: 2)
            if index.isMultiple(of: 3) { details.media = .video }
            if index.isMultiple(of: 5) { details.trashed = Date() }
            return PhotoItem(details: details, isWaiting: false)
        }
        let summaries = PhotosModel.summaries(items)
        for scope in [PhotosModel.Scope.library, .videos, .favourites, .recentlyDeleted, .album(album)] {
            let filtered = PhotosModel.items(items, in: scope, albums: [album])
            #expect(summaries[scope]?.count == filtered.count)
            if scope != .recentlyDeleted { #expect(summaries[scope]?.first?.id == filtered.first?.id) }
        }
        #expect(PhotosModel.summaries([]).isEmpty)
    }

    @MainActor @Test func summaryCacheInvalidatesAcrossFavouriteAlbumAndTrashMutations() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(), store: FakeStore(), rows: FakeRows())
        _ = try await library.add(samplePhoto(width: 300, height: 200))
        let model = PhotosModel(library: library)
        await model.load()
        let item = try #require(model.items.first)
        let album = try #require(await model.makeAlbum(named: "Trail"))

        // Warm cached summaries, then mutate favourite, album membership, and trash.
        #expect(model.summary(for: .library).count == 1)
        #expect(model.summary(for: .favourites).count == 0)
        #expect(model.summary(for: .album(album.id)).count == 0)
        #expect(model.summary(for: .recentlyDeleted).count == 0)

        await model.toggleFavourite(item)
        #expect(model.summary(for: .favourites).count == 1)

        let faved = try #require(model.items.first)
        await model.set(faved, in: album, true)
        #expect(model.summary(for: .album(album.id)).count == 1)

        let inAlbum = try #require(model.items.first)
        await model.moveToRecentlyDeleted(inAlbum)
        #expect(model.summary(for: .library).count == 0)
        #expect(model.summary(for: .favourites).count == 0)
        #expect(model.summary(for: .album(album.id)).count == 0)
        #expect(model.summary(for: .recentlyDeleted).count == 1)
    }
}
