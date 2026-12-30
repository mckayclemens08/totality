#if DEBUG
import Foundation
import TotalityUI

extension PhotosModel {
    /// The Photos screens `-show photos -at …` opens on, filled with made-up photos kept in memory only.
    /// There's no library behind a sample, so nothing here reaches an account.
    public func applyDebugRoute(_ route: String?) {
        guard account == nil else { return }
        applyDebugSample()
        let now = Date()
        let scenes = ["lake1", "pine1", "dusk1", "night1"]
        func id(_ group: Int, _ index: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-0000-0000-0000-000000%02d%04d", group, index))!
        }
        let trail = PhotoAlbum(id: id(6, 1), owner: "sample", name: "Naomi Peak", created: now)
        let desert = PhotoAlbum(id: id(6, 2), owner: "sample", name: "Desert nights", created: now)
        let more = (0..<14).map { index in
            let taken = now.addingTimeInterval(Double(-(index + 4) * 3 * 86_400))
            var details = PhotoDetails(
                id: id(5, index + 5), owner: "sample", original: UUID(), thumbnail: UUID(), added: taken, taken: taken,
                width: 1200, height: 900, type: "public.jpeg", byteCount: 100_000
            )
            details.albums = [index.isMultiple(of: 2) ? trail.id : desert.id]
            if index == 0 { details.caption = "Snow at the pass" }
            if index == 1 { details.isFavourite = true }
            if index == 2 { details.media = .video; details.duration = 42 }
            if index >= 10 { details.trashed = now.addingTimeInterval(Double(-(index - 9) * 86_400)) }
            return PhotoItem(details: details, isWaiting: false)
        }
        items += more
        albums = [trail, desert]
        for (index, item) in items.enumerated() {
            if let data = DebugSampleAssets.picture(scenes[index % scenes.count]),
               let image = PhotoImport.image(from: data, side: PhotoImport.thumbnailSide) {
                keep(image, for: item.id)
            }
        }
        debugRoute = route
    }
}
#endif
