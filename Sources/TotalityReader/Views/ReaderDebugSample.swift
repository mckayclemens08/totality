#if DEBUG
import Foundation
import TotalityUI

extension ReaderModel {
    /// Seeds the approved mockup's sample book (`The Living Mountain`) in memory only.
    public func applyDebugSample(at route: String?) {
        applyDebugSample()
        if let route { applyDebugRoute(route) }
    }

    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        let item = ReaderItem(
            id: id,
            kind: .file,
            title: "The Living Mountain",
            mime: "application/epub+zip",
            byteCount: 1_240_000,
            createdAt: Date(),
            updatedAt: Date(),
            listenPosition: 0
        )
        library = ReaderLibrary(items: [item], folders: [])
        isHomeSample = true
        homePlace = "Page 41 of 114"
        homePlaceID = id
        homeReadingFraction = 41.0 / 114
        showingSavedCopy = false
        libraryRefreshFailed = false
        phase = .ready
        DebugSampleAssets.readerHeroBackground = "pine4"
        DebugSampleAssets.readerCoverScene = "dawn1"
    }
}
#endif
