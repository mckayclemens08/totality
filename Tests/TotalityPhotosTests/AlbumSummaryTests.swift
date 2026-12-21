import Foundation
import Testing
@testable import TotalityPhotos

@Suite struct AlbumSummaryTests {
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
}
