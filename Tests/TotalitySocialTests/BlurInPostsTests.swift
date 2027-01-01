import Foundation
import Testing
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
}
