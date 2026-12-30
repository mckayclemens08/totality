import Foundation
import Testing
@testable import TotalityPhotos

@Suite struct PhotoSelectionTests {
    @Test func selectingStopsAtOneHundred() {
        var selection = PhotoSelection()
        let ids = (0..<PhotoSelection.limit).map { _ in UUID() }
        for id in ids { #expect(selection.toggle(id)) }
        #expect(selection.toggle(UUID()) == false)
        #expect(selection.count == 100)
        #expect(selection.toggle(ids[0]))
        #expect(selection.count == 99)
        #expect(selection.title == "99 selected")
    }

    @MainActor @Test func manyGoIntoAnAlbumAndToRecentlyDeletedAndDeletingTheAlbumKeepsThem() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(), store: FakeStore(), rows: FakeRows())
        _ = try await library.add(samplePhoto(width: 300, height: 200))
        _ = try await library.add(samplePhoto(width: 200, height: 300))
        let model = PhotosModel(library: library)
        await model.load()
        let album = try #require(await model.makeAlbum(named: "Uintas"))
        await model.add(model.items, to: album)
        #expect(model.items(in: .album(album.id)).count == 2)
        await model.deleteAlbum(album)
        #expect(model.items(in: .library).count == 2)
        await model.moveToRecentlyDeleted(model.items)
        #expect(model.items(in: .library).isEmpty)
        #expect(model.items(in: .recentlyDeleted).count == 2)
    }
}
