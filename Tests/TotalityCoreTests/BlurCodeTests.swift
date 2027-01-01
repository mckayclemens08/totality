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

    @Test("A code made on the phone is still there next time")
    func shelf() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let code = try #require(BlurCode.make(try twoColours()))
        BlurShelf(file: file).keep(code, for: "a")
        #expect(BlurShelf(file: file).code(for: "a") == code)
        #expect(BlurShelf(file: file).code(for: "b") == nil)
    }
}
