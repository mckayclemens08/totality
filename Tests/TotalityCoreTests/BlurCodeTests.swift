import CoreGraphics
import Foundation
import Testing
@testable import TotalityCore

@Suite struct BlurCodeTests {
    /// Red on the left, blue on the right.
    private func twoColours() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 30, y: 0, width: 30, height: 40))
        return try #require(context.makeImage())
    }

    @Test("A code is small and comes back as the picture's colours, where they were")
    func roundTrip() throws {
        let code = try #require(BlurCode.make(try twoColours()))
        #expect(code.count == BlurCode.length)
        #expect(code.count < 40)
        let soft = try #require(BlurCode.image(code))
        let bytes = try #require(soft.dataProvider?.data) as Data
        let left = (soft.height / 2) * soft.bytesPerRow
        let right = left + (soft.width - 1) * 4
        #expect(bytes[left] > 200 && bytes[left + 2] < 60)
        #expect(bytes[right + 2] > 200 && bytes[right] < 60)
    }

    @Test("Anything that isn't a code gives nothing")
    func hostile() {
        #expect(BlurCode.image(nil) == nil)
        #expect(BlurCode.image(Data()) == nil)
        #expect(BlurCode.image(Data([1])) == nil)
        #expect(BlurCode.image(Data(repeating: 1, count: BlurCode.length + 1)) == nil)
        #expect(BlurCode.image(Data(repeating: 9, count: BlurCode.length)) == nil)
        #expect(BlurCode.image(Data(repeating: 1, count: 1_000_000)) == nil)
        // A slice whose indices don't start at zero is still read from its own start.
        let long = Data([7, 7]) + Data([1]) + Data(repeating: 200, count: BlurCode.length - 1)
        #expect(BlurCode.image(long.dropFirst(2)) != nil)
        #expect(BlurCode.make(data: Data("not a picture".utf8)) == nil)
    }

    @Test("A code made on the phone is still there next time, sealed on disk and gone at sign-out")
    func shelf() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let readable = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("old readable codes".utf8).write(to: readable)
        func store() -> SavedSnapshotStore {
            let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            return SavedSnapshotStore(directory: folder, sealer: { plain, _ in Data(plain.map { $0 ^ 0x5a }) },
                                      opener: { sealed, _ in Data(sealed.map { $0 ^ 0x5a }) }, idForKey: { _ in id })
        }
        let code = try #require(BlurCode.make(try twoColours()))
        let shelf = BlurShelf(old: readable, pause: .milliseconds(20))
        #expect(!FileManager.default.fileExists(atPath: readable.path), "the readable file of an earlier build goes")
        await shelf.open(store())
        shelf.keep(code, for: "a")
        // The batch delay doesn't guarantee the utility task has finished its atomic write.
        let reader = store()
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await reader.load([String: Data].self, key: "blur-shelf") != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let next = BlurShelf()
        await next.open(store())
        #expect(next.code(for: "a") == code)
        #expect(next.code(for: "b") == nil)
        next.forget()
        #expect(next.code(for: "a") == nil)

        // Without a sealed store, nothing is written anywhere.
        let loose = BlurShelf(pause: .milliseconds(1))
        loose.keep(code, for: "c")
        try await Task.sleep(for: .milliseconds(50))
        let after = BlurShelf()
        await after.open(store())
        #expect(after.code(for: "c") == nil)
    }
}
