import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityPhotos

@MainActor @Suite(ScratchFolder()) struct PhotoPreviewTests {
    @Test func onlySealedDetailsCarryThePreviewAcrossDevices() async throws {
        let account = UUID().uuidString.lowercased(), key = try ContentRootKey.generate()
        let store = FakeStore(), rows = FakeRows()
        let (phone, cache) = try newLibrary(account: account, key: key, store: store, rows: rows)
        let item = try await phone.add(samplePhoto(width: 200, height: 300))
        let code = try #require(item.details.blur)
        let thumbnail = try await phone.thumbnail(of: item)
        #expect(BlurCode.make(data: thumbnail) == code)
        #expect(item.details.displayRatio == CGFloat(2) / 3)
        func checkCache() throws {
            for name in try cache.names() {
                #expect(!name.contains(code.base64EncodedString()))
                let bytes = try #require(try cache.read(name))
                #expect(bytes.range(of: code) == nil)
                #expect(bytes.range(of: code.base64EncodedData()) == nil)
            }
        }
        try checkCache()
        _ = await phone.upload()
        try checkCache()
        let savedRows = await rows.rows
        let row = try #require(savedRows[account]?[item.id])
        for bytes in await store.all() + [row.details] {
            #expect(bytes.range(of: code) == nil)
            #expect(bytes.range(of: code.base64EncodedData()) == nil)
        }
        let (other, _) = try newLibrary(account: account, key: key, store: store, rows: rows)
        let received = try #require(try await other.list().items.first)
        #expect(received.details.blur == code)
    }

    @Test func openingAnOlderPhotoUpgradesItOnceWithoutReplacingEdits() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(),
                                          store: FakeStore(), rows: FakeRows())
        let added = try await library.add(samplePhoto())
        _ = await library.upload()
        let old = try await library.change(added) { $0.blur = nil }
        let model = PhotosModel(library: library, syncSource: nil)
        await model.showStoredLibrary()
        #expect(model.items.first?.details.blur == nil)
        let image = try #require(await model.thumbnail(old))
        await model.setCaption(old, to: "Dawn")
        await model.rememberBlur(old, image: image)
        let upgraded = try #require(try await library.list().items.first)
        #expect(upgraded.details.blur == BlurCode.make(image))
        #expect(upgraded.details.caption == "Dawn")
        await model.rememberBlur(old, image: image)
        #expect(try await library.list().items.first == upgraded)
    }

    @Test func savedAlbumsAndPicturesWinBeforeRefresh() async throws {
        let (library, _) = try newLibrary(account: UUID().uuidString.lowercased(), key: .generate(),
                                          store: FakeStore(), rows: FakeRows())
        let model = PhotosModel(library: library, syncSource: nil)
        await model.showStoredLibrary()
        #expect(model.phase == .loading)
        let album = try await library.makeAlbum(named: "Uintas")
        let photo = try await library.add(samplePhoto())
        _ = try await library.change(photo) { $0.albums = [album.id] }
        await model.showStoredLibrary()
        #expect(model.phase == .ready)
        #expect(model.albums.first?.id == album.id)
        let cover = try #require(model.summary(for: .album(album.id)).first)
        #expect(cover.details.blur == photo.details.blur)
        let thumb = try #require(await model.thumbnail(cover))
        #expect(model.cachedThumbnail(cover) != nil)
        let opened = try await model.viewerImage(cover, side: 1024)
        #expect(opened.info.latitude != nil)
        let full = opened.image
        for view in [PhotoPreview(item: cover, thumbnail: nil), PhotoPreview(item: cover, thumbnail: thumb),
                     PhotoPreview(item: cover, thumbnail: thumb, full: full)] {
            let renderer = ImageRenderer(content: view.frame(width: 240))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == 240 && image.height == 180)
        }
    }
}
