#if DEBUG
import Testing
@testable import TotalityPhotos

@Suite struct PhotoDebugRouteTests {
    @MainActor @Test func aSampleRouteHasSomethingToShowAndNoAccount() {
        let model = PhotosModel(library: nil)
        model.applyDebugRoute("trash")
        #expect(model.account == nil)
        #expect(model.canSync == false)
        #expect(model.debugRoute == "trash")
        #expect(model.albums.count == 4)
        #expect(model.items(in: .recentlyDeleted).count == 4)
        #expect(model.items(in: .videos).count == 1)
    }

    @Test(arguments: [("photo-search", "search"), ("photo-select", "select"), ("photo-add", "add"), ("photo-sync", "sync"),
                      ("photo-trash", "trash"), ("m-photo", "viewer"), ("m-album", "album"), ("toalbum", "toalbum")])
    func thePictureListsNamesAreAccepted(name: String, expected: String) {
        #expect(PhotosModel.debugRouteName(name) == expected)
    }

    @MainActor @Test func offlineKeepsTheGridAndFailedOffersToTryAgain() {
        let offline = PhotosModel(library: nil)
        offline.applyDebugState("offline")
        #expect(offline.phase == .ready && !offline.items.isEmpty)
        let failed = PhotosModel(library: nil)
        failed.applyDebugState("failed")
        #expect(failed.fix == .tryAgain)
    }
}
#endif
