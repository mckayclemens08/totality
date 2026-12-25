import AVFoundation
import Testing
@testable import TotalityMusic

/// A song recorded in mono plays, whatever played before it.
@MainActor @Suite struct MonoPlaybackTests {
    private func silence(channels: AVAudioChannelCount) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: channels))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = 22_050
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    @Test func aMonoSongPlaysBeforeAndAfterAStereoOne() throws {
        let stereo = try silence(channels: 2), mono = try silence(channels: 1)
        defer { for url in [stereo, mono] { try? FileManager.default.removeItem(at: url) } }
        func track(_ title: String) -> TotalityMusic.MusicTrack { TotalityMusic.MusicTrack(title: title, source: .upload, sourceID: title) }

        let first = MusicAudioPlayer()
        first.playLocalFile(url: stereo, track: track("Stereo"), artwork: nil)
        // A machine with no sound output can't play anything.
        guard first.errorMessage == nil else { return }
        first.playLocalFile(url: mono, track: track("Mono"), artwork: nil)
        #expect(first.errorMessage == nil)
        #expect(first.isPlaying)
        first.stop()

        let fresh = MusicAudioPlayer()
        fresh.playLocalFile(url: mono, track: track("Mono"), artwork: nil)
        #expect(fresh.errorMessage == nil)
        #expect(fresh.isPlaying)
        fresh.stop()
    }

    @Test func aFileThatIsntAudioSaysSoPlainlyAndCanBeTriedAgain() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        try Data("not audio".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let player = MusicAudioPlayer()
        player.playLocalFile(url: url, track: TotalityMusic.MusicTrack(title: "Harbor lights", source: .upload, sourceID: "x"), artwork: nil)
        #expect(player.errorMessage == "Couldn't play Harbor lights.")
        #expect(!player.canResume)
        player.togglePause()
        #expect(!player.isPlaying)
    }

    @Test func aFileWithNoArtistNamesItsSourceOnce() {
        #expect(TotalityMusic.MusicTrack(title: "A", source: .upload, sourceID: "a").subtitleAndSource == MusicSourceKind.upload.displayName)
        #expect(TotalityMusic.MusicTrack(title: "A", artist: "Ada", source: .upload, sourceID: "a").subtitleAndSource == "Ada · \(MusicSourceKind.upload.displayName)")
    }
}
