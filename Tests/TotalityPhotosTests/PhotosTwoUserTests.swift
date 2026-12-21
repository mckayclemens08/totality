import Foundation
import Testing
import TotalityCore
@testable import TotalityPhotos

/// Photos two-user device case (docs/two-user-test-plan.md §§1–2; private row RLS in `backend-tests/photos.test.js`).
/// §2 cases:
/// 1. Cross-key: B's key fails with `CryptoError.authenticationFailed` on A's sealed photo bytes and `.pmeta` metadata.
/// 2. Forged ID swap: AAD binds `ContentCipher` ciphertext to `photoID`/`albumID` (`CryptoError.authenticationFailed` on ID swap); end-to-end library `SealedObject` swap waits for Layer B library sync fixture.
/// 3. Same-phone switch: second account using the shared `FileBlobStore` cache reads empty `albums()`.
/// 4-5. Recipient-only opening of username shares & deletion: recipient resolution waits for Layer C.
@Suite struct PhotosAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let rows = FakeRows(), store = FakeStore()
        let alice = UUID().uuidString.lowercased(), sam = UUID().uuidString.lowercased()
        let (a, cache) = try newLibrary(account: alice, key: .generate(), store: store, rows: rows)
        let album = try await a.makeAlbum(named: "Camp")
        let (b, _) = try newLibrary(account: sam, key: .generate(), store: store, rows: rows, cache: cache)
        #expect(try await b.albums().albums.isEmpty)
        #expect(try await a.albums().albums == [album])
    }

    @Test func anotherKeyCannotOpenSealedPhotoBytesOrMetadata() throws {
        let keyA = try ContentRootKey.generate()
        let keyB = try ContentRootKey.generate()
        let photoID = UUID()
        let sealed = try ContentCipher.seal(
            Data("marigold-photo-bytes".utf8),
            key: keyA.objectKey(for: photoID, purpose: .photo),
            objectID: photoID
        )
        #expect(throws: CryptoError.authenticationFailed) {
            try ContentCipher.open(sealed, key: keyB.objectKey(for: photoID, purpose: .photo), objectID: photoID)
        }
        #expect(throws: CryptoError.authenticationFailed) {
            try ContentCipher.open(sealed, key: keyA.objectKey(for: photoID, purpose: .photo), objectID: UUID())
        }
        let reopened = try ContentCipher.open(sealed, key: keyA.objectKey(for: photoID, purpose: .photo), objectID: photoID)
        #expect(reopened == Data("marigold-photo-bytes".utf8))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-2u-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FileBlobStore(directory: dir)
        let albumID = UUID()
        let meta = try ContentCipher.seal(Data("Marigold album".utf8), key: keyA.objectKey(for: albumID, purpose: .photoAlbum), objectID: albumID)
        try store.write(meta, as: albumID.uuidString.lowercased() + ".pmeta")
        let bytes = try #require(try store.read(albumID.uuidString.lowercased() + ".pmeta"))
        #expect(throws: CryptoError.authenticationFailed) {
            try ContentCipher.open(bytes, key: keyB.objectKey(for: albumID, purpose: .photoAlbum), objectID: albumID)
        }
    }
}
