import Foundation
import Testing
@testable import TotalityPhotos

@Suite(ScratchFolder()) struct PhotoSelectionTests {
    @Test func selectingStopsAtOneHundred() {
        var selection = PhotoSelection()
        let ids = (0..<PhotoSelection.limit).map { _ in UUID() }
        for id in ids {
            let added = selection.toggle(id)
            #expect(added)
        }
        let oneMore = selection.toggle(UUID())
        #expect(!oneMore)
        #expect(selection.count == 100)
        let takenOut = selection.toggle(ids[0])
        #expect(takenOut)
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

@Suite(ScratchFolder()) struct PhotoAddStopTests {
    @MainActor @Test func stoppingKeepsWhatIsInAndStartsNoMore() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(), store: FakeStore(), rows: FakeRows())
        let model = PhotosModel(library: library)
        await model.load()
        let first = samplePhoto(width: 300, height: 200), second = samplePhoto(width: 200, height: 300)
        await model.add(picks: [
            .photo { await model.stopAdding(); return first },
            .photo { second },
        ])
        #expect(model.items.count == 1)
        #expect(model.isAdding == false)
        // A new add is not held back by the last Stop.
        await model.add(picks: [.photo { second }])
        #expect(model.items.count == 2)
    }
}

@Suite(ScratchFolder()) struct PhotoSearchMatchTests {
    @MainActor @Test func captionsAndAlbumNamesMatchAndDeletedPhotosDoNot() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(), store: FakeStore(), rows: FakeRows())
        _ = try await library.add(samplePhoto(width: 300, height: 200))
        let model = PhotosModel(library: library)
        await model.load()
        _ = await model.makeAlbum(named: "Snow days")
        await model.setCaption(try #require(model.items.first), to: "Snow at the pass")
        #expect(model.matches("snow").captions.count == 1)
        #expect(model.matches("snow").albums.map(\.name) == ["Snow days"])
        #expect(model.matches("  ").captions.isEmpty)
        await model.moveToRecentlyDeleted(try #require(model.items.first))
        #expect(model.matches("snow").captions.isEmpty)
    }
}
