import Foundation

extension MusicTrack {
    /// Only a song on a service has a public link; your own files and server songs don't.
    public var canShare: Bool { [.appleMusic, .spotify, .youTubeMusic].contains(source) }

    var spotifyShareItem: MusicShareItem? {
        guard source == .spotify, let match = sourceID.wholeMatch(of: /spotify:track:([A-Za-z0-9]+)/),
              let url = URL(string: "https://open.spotify.com/track/\(match.1)") else { return nil }
        return MusicShareItem(id: id, title: title, artist: artist, source: .spotify, url: url)
    }
}

extension MusicModel {
    /// The one public link for a song, from the song's own service.
    public func shareItem(for track: MusicTrack) async -> MusicShareItem? {
        switch track.source {
        case .appleMusic: await providers.publicAppleMusicShareItem(for: track)
        case .spotify: track.spotifyShareItem
        case .youTubeMusic: await providers.publicYouTubeShareItem(for: track)
        default: nil
        }
    }
}
