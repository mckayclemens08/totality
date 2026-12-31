import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

struct GroupOriginTests {
    @Test func whereAFileCameFromIsSealedAndReachesTheOtherDevice() async throws {
        let key = try ContentRootKey.generate()
        let here = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        let there = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        let file = UUID()
        let origin = GroupOrigin(doc: "!doc", folder: ReaderPlace(id: UUID(), title: "Secret trip"), files: [
            file: .init(item: UUID(), stamp: "1", hash: "h", sent: [UUID()], at: Date(timeIntervalSince1970: 1)),
        ])
        try await here.keepGroupOrigin(origin)
        for id in try await here.sealedObjectIDs() {
            let object = try #require(try await here.sealedObject(id))
            #expect(!String(decoding: object.meta, as: UTF8.self).contains("Secret"))
            try await there.store(object, ifLocalHash: nil)
        }
        #expect(await there.groupOrigin("!doc") == origin)
        #expect(await there.groupOrigin("!other") == nil)
    }
}
