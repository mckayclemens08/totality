#if DEBUG
import Foundation
import TotalityUI

extension MusicModel {
    /// Seeds the approved mockup's sample track (`Harbor Lights / The Tidewater Band`) in memory only.
    public func applyDebugSample() {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000001101")!
        let track = MusicTrack(
            id: id,
            title: "Harbor Lights",
            artist: "The Tidewater Band",
            album: "Harbor Lights",
            duration: 214,
            source: .upload,
            sourceID: id.uuidString
        )
        catalog.tracks = [track]
        DebugSampleAssets.sceneOverrides[id.uuidString] = "dusk4"
        phase = .ready
    }
}
#endif
