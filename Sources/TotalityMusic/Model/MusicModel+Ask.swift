import Foundation

extension MusicModel {
    /// Puts a library track next in the queue for Ask Totality. Returns false when it isn't in the library.
    public func playNextForAsk(_ id: UUID) -> [String: String]? {
        guard let track = catalog.tracks.first(where: { $0.id == id }) else { return nil }
        let insertion = queue.isEmpty ? 0 : min(queue.count, queueIndex + 1)
        playNext(track)
        return ["index": String(insertion), "current": String(queueIndex),
                "queue": queue.map { $0.id.uuidString }.joined(separator: ",")]
    }

}
