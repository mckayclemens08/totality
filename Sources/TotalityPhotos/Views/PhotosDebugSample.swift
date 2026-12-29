#if DEBUG
import Foundation
import TotalityUI

extension PhotosModel {
    /// Seeds the approved mockup's 4 sample Photos thumbnails (`lake1`, `pine1`, `dusk1`, `night1`) in memory only.
    public func applyDebugSample() {
        let now = Date()
        items = (0..<4).map { idx in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000005%02d", idx + 1))!
            let details = PhotoDetails(
                id: id,
                owner: "sample",
                original: UUID(),
                thumbnail: UUID(),
                added: now.addingTimeInterval(Double(-idx * 3600)),
                taken: now.addingTimeInterval(Double(-idx * 3600)),
                width: 1200,
                height: 900,
                type: "public.jpeg",
                byteCount: 100_000
            )
            return PhotoItem(details: details, isWaiting: false)
        }
        DebugSampleAssets.photoScenes = ["lake1", "pine1", "dusk1", "night1"]
        isOffline = false
        phase = .ready
    }
}
#endif
