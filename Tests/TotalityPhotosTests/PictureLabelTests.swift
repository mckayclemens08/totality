import Foundation
import Testing
import TotalityCore
@testable import TotalityPhotos

@Suite struct PictureLabelTests {
    @MainActor @Test func wordsAreSealedSearchableAndGoWithThePhoto() async throws {
        let account = UUID().uuidString.lowercased()
        let store = FakeStore(), rows = FakeRows()
        let (library, cache) = try newLibrary(account: account, key: .generate(), store: store, rows: rows,
                                              labeler: { _ in ["zebrafinch"] })
        let added = try await library.add(samplePhoto(width: 300, height: 200))
        #expect(added.details.labels == ["zebrafinch"])
        _ = await library.upload()

        // Nothing kept here or sent up says the word readably.
        let word = Data("zebrafinch".utf8)
        for name in try cache.names() { #expect(try cache.read(name)?.range(of: word) == nil) }
        #expect(await store.all().allSatisfy { $0.range(of: word) == nil })

        let model = PhotosModel(library: library)
        await model.load()
        #expect(model.matches("zebra").things.map(\.id) == [added.id])
        #expect(model.matches("zebra").captions.isEmpty)

        let item = try #require(model.items.first)
        await model.moveToRecentlyDeleted(item)
        #expect(model.matches("zebra").things.isEmpty)
        await model.emptyRecentlyDeleted()
        #expect(model.items.isEmpty)
    }

    @MainActor @Test func olderPicturesAreLookedAtOnce() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(), store: FakeStore(),
                                          rows: FakeRows(), labeler: { _ in nil })
        _ = try await library.add(samplePhoto(width: 300, height: 200))
        let model = PhotosModel(library: library)
        await model.load()
        #expect(model.items.first?.details.labels == nil)
        await model.labelRest { _ in ["dog"] }
        #expect(model.matches("dog").things.count == 1)
        await model.labelRest { _ in ["cat"] }
        #expect(model.matches("cat").things.isEmpty)
    }

    @Test func somethingThatIsntAPictureHasNoAnswer() {
        #expect(PictureLabels.read(Data("not a picture".utf8)) == nil)
    }
}
