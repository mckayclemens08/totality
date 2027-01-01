#if DEBUG
import Foundation
import TotalityUI

extension MusicModel {
    static func sampleID(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 1100 + number))!
    }

    /// The mockup's made-up library, kept in memory only. Nothing here is written to the vault or an account.
    public func applyDebugSample() {
        holdSample()
        let songs: [(String, String, String, MusicSourceKind, TimeInterval, String, Bool)] = [
            ("Harbor Lights", "The Tidewater Band", "Harbor Lights", .upload, 232, "dusk4", true),
            ("Slow Water", "The Pines", "Slow Water", .appleMusic, 201, "night4", false),
            ("Ridge Line", "Owen Hale", "Ridge Line", .upload, 188, "pine1", false),
            ("Night Drive", "Mira Vance", "Night Drive", .spotify, 244, "lake4", true),
            ("Salt Flats", "The Pines", "Salt Flats", .youTubeMusic, 216, "storm1", true),
        ]
        catalog.tracks = songs.enumerated().map { index, song in
            let id = Self.sampleID(index + 1)
            DebugSampleAssets.sceneOverrides[id.uuidString] = song.5
            return MusicTrack(
                id: id, title: song.0, artist: song.1, album: song.2, duration: song.4, source: song.3,
                sourceID: id.uuidString, isLiked: song.6
            )
        }
        let playlists = [("Drive up", [1, 2, 3], "pine1"), ("Slow mornings", [2, 4], "lake4"), ("Road home", [5], "night4")]
        catalog.playlists = playlists.enumerated().map { index, playlist in
            DebugSampleAssets.sceneOverrides[playlist.0] = playlist.2
            return MusicPlaylist(
                id: Self.sampleID(20 + index), name: playlist.0, trackIDs: playlist.1.map(Self.sampleID)
            )
        }
        phase = .ready
    }

    /// 6 hr 12 min spread over the week that holds `date`, for the sample's card. Never saved.
    static func sampleWeek(ending date: Date) -> ListeningHistory.Totals {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: date)
        let todayIndex = (calendar.component(.weekday, from: today) + 5) % 7
        let minutes = [52, 90, 34, 112, 77, 7, 0]
        var totals: ListeningHistory.Totals = [:]
        for (index, value) in minutes.enumerated() {
            guard let day = calendar.date(byAdding: .day, value: index - todayIndex, to: today) else { continue }
            totals[ListeningHistory.dayKey(for: day, calendar: calendar)] = TimeInterval(value * 60)
        }
        return totals
    }

    /// The Music screens `-show music -at …` opens on: `more`, `song`, `player`, `mqueue`, `playlists`,
    /// `playlist`, `liked`, `music-search`, `connections` or `lock`. `-as` picks empty, offline, failed or loading.
    public func applyDebugRoute(_ route: String?, state: String) {
        applyDebugSample()
        sampleRefreshFailed = state == "failed"
        switch state {
        case "empty":
            catalog = MusicCatalog()
        case "loading":
            catalog = MusicCatalog()
            phase = .loading
        default:
            break
        }
        if route == "player" || route == "mqueue" || route == "lock" || route == "music" { showSampleQueue(catalog.tracks) }
        debugRoute = route
    }
}
#endif
