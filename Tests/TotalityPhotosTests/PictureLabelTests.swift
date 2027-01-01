import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
@testable import TotalityPhotos

@Suite(ScratchFolder()) struct PictureLabelTests {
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

    @Test func somethingThatIsntAPictureHasNoAnswer() async {
        #expect(await PictureLabels.read(Data("not a picture".utf8)) == nil)
    }

    /// Many at once used to leave each other waiting for good.
    // Usually 5 seconds. On a busy Mac, Apple's recognizer can stall for two minutes before it answers.
    @Test(.timeLimit(.minutes(4))) func manyPicturesAtOnceAllFinish() async throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let made = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(made, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        let picture = made as Data
        let finished = await withTaskGroup(of: Void.self, returning: Int.self) { group in
            for _ in 0..<24 { group.addTask { _ = await PictureLabels.read(picture) } }
            var count = 0
            for await _ in group { count += 1 }
            return count
        }
        #expect(finished == 24)
    }
}
