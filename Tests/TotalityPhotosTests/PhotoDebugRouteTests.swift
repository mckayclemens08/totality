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
        #expect(model.albums.count == 2)
        #expect(model.items(in: .recentlyDeleted).count == 4)
        #expect(model.items(in: .videos).count == 1)
    }
}
#endif
