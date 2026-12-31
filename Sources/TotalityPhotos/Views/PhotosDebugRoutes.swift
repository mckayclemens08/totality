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
        let lastMonth = Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now
        func id(_ group: Int, _ index: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-0000-0000-0000-000000%02d%04d", group, index))!
        }
        let names = ["Naomi Peak", "Uintas", "Desert nights", "Home"]
        albums = names.enumerated().map { PhotoAlbum(id: id(6, $0.offset + 1), owner: "sample", name: $0.element, created: now) }
        // The mockup's two months, in its order, then four in Recently deleted.
        let scenes = ["lake1", "pine1", "dusk1", "dawn1", "night1", "storm1", "lake4", "dawn4", "pine4",
                      "lake4", "dawn4", "pine4", "dusk4", "night4", "storm4", "lake1", "pine1", "dusk1", "night1"]
        items = scenes.indices.map { index in
            let taken = (index < 9 ? now : lastMonth).addingTimeInterval(Double(-index * 60))
            var details = PhotoDetails(
                id: id(5, index + 1), owner: "sample", original: UUID(), thumbnail: UUID(), added: taken, taken: taken,
                width: 1200, height: 900, type: "public.jpeg", byteCount: 100_000
            )
            details.albums = [albums[index % albums.count].id]
            if index == 3 {
                details.albums = [albums[0].id]
                details.caption = "Snow at the pass"
            }
            if index == 5 { details.isFavourite = true }
            if index == 6 { details.media = .video; details.duration = 42 }
            if ["lake1", "storm1", "storm4"].contains(scenes[index]) { details.labels = ["snow", "mountain"] }
            if index >= 15 { details.trashed = now.addingTimeInterval(Double(-(index - 14) * 86_400)) }
            return PhotoItem(details: details, isWaiting: false)
        }
        for (index, item) in items.enumerated() {
            if let data = DebugSampleAssets.picture(scenes[index]),
               let image = PhotoImport.image(from: data, side: PhotoImport.thumbnailSide) {
                keep(image, for: item.id)
            }
        }
        debugRoute = Self.debugRouteName(route)
        if debugRoute == "sync" {
            var record = SyncRecord()
            record.isOn = true
            record.start = now
            let earlier = Calendar.current.date(byAdding: .month, value: -9, to: now) ?? now
            record.months = [LibrarySync.month(of: earlier, .current)]
            syncRecord = record
        }
    }

    /// The picture list's names (`photo-search`, `m-album`) and the short ones. A menu can't be forced open,
    /// so its route shows the page it opens from.
    nonisolated static func debugRouteName(_ route: String?) -> String? {
        switch route {
        case "m-photo": "viewer"
        case "m-photos": nil
        case "m-album": "album"
        default: route.map { $0.hasPrefix("photo-") ? String($0.dropFirst(6)) : $0 }
        }
    }

    /// `-show photos -as …`: offline keeps the saved grid, failed says so with Try again.
    public func applyDebugState(_ state: String) {
        guard account == nil else { return }
        switch state {
        case "offline":
            applyDebugRoute(nil)
            isOffline = true
        case "empty":
            applyDebugSample()
            items = []
        case "loading": phase = .loading
        case "failed":
            phase = .unavailable(title: "Photos couldn't load", detail: "Something went wrong reading your photos. Try again in a moment.")
            fix = .tryAgain
        default: break
        }
    }
}
#endif
