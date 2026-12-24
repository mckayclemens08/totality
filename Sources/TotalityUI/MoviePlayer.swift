import AVFoundation
import AVKit
import SwiftUI

/// The sound rule for anything Totality plays: with the sound on it plays even when the iPhone is on silent,
/// and takes over from other apps. Muted, it leaves whatever else is playing alone.
public enum PlaybackSession {
    public static func use(sound: Bool) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if sound {
            try? session.setCategory(.playback)
        } else if session.category != .playback {
            try? session.setCategory(.ambient, options: .mixWithOthers)
        }
        try? session.setActive(true)
        #endif
    }
}

/// One video, playing the one way it does everywhere. `player` goes to `PlayerPicture`, and to `PlayerBar`
/// where there are controls.
@MainActor
public final class MoviePlayer {
    public let player: AVPlayer
    private let sound: Bool
    private var loop: NSObjectProtocol?

    public init(item: AVPlayerItem, sound: Bool = true, loops: Bool = false) {
        player = AVPlayer(playerItem: item)
        player.isMuted = !sound
        self.sound = sound
        guard loops else { return }
        player.actionAtItemEnd = .none
        loop = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak player] _ in
            MainActor.assumeIsolated {
                player?.seek(to: .zero)
                player?.play()
            }
        }
    }

    public convenience init(url: URL, sound: Bool = true, loops: Bool = false) {
        self.init(item: AVPlayerItem(url: url), sound: sound, loops: loops)
    }

    public func play() {
        PlaybackSession.use(sound: sound)
        player.play()
    }

    public func pause() { player.pause() }

    /// For good, when it leaves the screen. Its file can be removed straight after.
    public func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let loop { NotificationCenter.default.removeObserver(loop) }
        loop = nil
    }
}

/// A player drawn straight into the view, with no controls of its own.
#if os(iOS)
public struct PlayerSurface: UIViewRepresentable {
    private let player: AVPlayer
    private let fill: Bool

    public init(player: AVPlayer, fill: Bool = false) {
        self.player = player
        self.fill = fill
    }

    public final class Surface: UIView {
        public override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    public func makeUIView(context: Context) -> Surface {
        let view = Surface()
        updateUIView(view, context: context)
        return view
    }

    public func updateUIView(_ view: Surface, context: Context) {
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}
#else
public struct PlayerSurface: NSViewRepresentable {
    private let player: AVPlayer
    private let fill: Bool

    public init(player: AVPlayer, fill: Bool = false) {
        self.player = player
        self.fill = fill
    }

    public func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
        view.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}
#endif
