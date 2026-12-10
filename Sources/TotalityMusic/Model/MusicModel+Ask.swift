import Foundation

extension MusicModel {
    /// Puts a library track next in the queue for Ask Totality. Returns false when it isn't in the library.
    public func playNextForAsk(_ id: UUID) -> Bool {
        guard let track = catalog.tracks.first(where: { $0.id == id }) else { return false }
        playNext(track)
        return true
    }

}
