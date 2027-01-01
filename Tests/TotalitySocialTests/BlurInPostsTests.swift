import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
@testable import TotalitySocial

@Suite struct BlurInPostsTests {
    @Test("The server gets a public photo's blur code, never a sealed one's")
    func whatGoesUp() throws {
        let code = Data(repeating: 1, count: 28)
        let open = PostMedia(kind: .photo, path: "a/b", size: 1, blur: code)
        let sealed = PostMedia(kind: .photo, path: "a/c", size: 1, key: "k", blur: code)
        #expect(open.forServer.blur == code)
        #expect(sealed.forServer.blur == nil)
        #expect(sealed.forServer.key == nil)
        // Inside the encrypted event the code travels whole, and posts without one still read.
        let read = try JSONDecoder().decode(PostMedia.self, from: JSONEncoder().encode(sealed))
        #expect(read.blur == code)
        let old = try JSONDecoder().decode(PostMedia.self, from: Data(#"{"kind":"photo","path":"a/b","size":1}"#.utf8))
        #expect(old.blur == nil)
    }

    @Test("A post made for friends sends its photo's code only inside the sealed event")
    @MainActor
    func insideTheSealedPart() async throws {
        let world = FakeSocialWorld()
        let rooms = FakeServer()
        let model = SocialModel(server: world.person("maya"), privateRooms: rooms.device(for: "maya"))
        await model.load()
        let bytes = try picture()
        let code = try #require(BlurCode.make(data: bytes))
        let post = try #require(await model.submitPost(.closeFriends, title: "", body: "The overlook.",
                                                      attachments: [Attachment(kind: .photo, data: bytes, width: 40, height: 40)]))
        #expect(post.media.first?.blur == code)
        // Nothing about the post reaches Social's server but the sealed file.
        #expect(world.posts.isEmpty)
        let uploaded = try #require(world.files.values.first)
        #expect(uploaded != bytes && uploaded.range(of: code) == nil)
        // The one place the code is sent is the event's body, which the room encrypts whole.
        let sent = rooms.rooms.values.flatMap(\.events).filter {
            guard case .post(_, _, _, let body) = $0 else { return false }
            return body.contains(code.base64EncodedString().replacingOccurrences(of: "/", with: "\\/"))
        }
        #expect(sent.count == 1)
        #expect(post.media.first?.forServer.blur == nil)
    }

    private func picture() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }
}
