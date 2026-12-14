import Foundation
import Observation
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// What to start on Spotify: a run of tracks or a whole playlist.
public struct SpotifyPlaybackRequest: Identifiable, Sendable {
    public let id = UUID()
    enum Source: Sendable {
        case tracks([String])
        case playlist(SpotifyPlaylist)
    }

    let title: String
    let subtitle: String
    let source: Source

    var artwork: URL? {
        guard case .playlist(let playlist) = source else { return nil }
        return playlist.artwork
    }

    var spotifyURL: URL? {
        let components: [String]
        switch source {
        case .tracks(let uris):
            guard let uri = uris.first else { return nil }
            components = uri.split(separator: ":").map(String.init)
        case .playlist(let playlist):
            components = ["spotify", "playlist", playlist.id]
        }
        guard components.count == 3, components[0] == "spotify",
              ["track", "playlist"].contains(components[1]),
              components[2].wholeMatch(of: /[A-Za-z0-9]+/) != nil else { return nil }
        return URL(string: "https://open.spotify.com/\(components[1])/\(components[2])")
    }

    public func shareItem(currentTrack: SpotifyCurrentTrack?) -> MusicShareItem? {
        guard let currentTrack, !currentTrack.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let match = currentTrack.uri.wholeMatch(of: /spotify:track:([A-Za-z0-9]+)/),
              let url = URL(string: "https://open.spotify.com/track/\(match.1)") else { return nil }
        return MusicShareItem(id: id, title: currentTrack.title, artist: currentTrack.artists, source: .spotify, url: url)
    }
}

/// The track Spotify reports as playing right now.
public struct SpotifyCurrentTrack: Equatable, Sendable {
    public let uri: String
    public let title: String
    public let artists: String
    public let album: String
    public let artwork: URL?

    public var subtitle: String {
        [artists, album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Spotify's Web Playback SDK, kept running for the whole app session so music carries on when its
/// screen closes. The web view is hidden; every control on screen is native.
@MainActor
@Observable
public final class SpotifyPlayer {
    public enum Status: Equatable {
        case idle, connecting, starting, active, failed
    }

    public private(set) var request: SpotifyPlaybackRequest?
    public private(set) var status = Status.idle
    public private(set) var track: SpotifyCurrentTrack?
    public private(set) var isPlaying = false
    public private(set) var position: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var canPrevious = false
    public private(set) var canNext = false
    public private(set) var canSeek = false
    public private(set) var problem: String?

    var shareItem: MusicShareItem? {
        guard status == .active, problem == nil else { return nil }
        return request?.shareItem(currentTrack: track)
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    /// Called with each play/pause change and position report, for listening history.
    @ObservationIgnored var onPlayback: ((Bool, TimeInterval?) -> Void)?
    /// Called whenever what's on screen changes, so the app-wide transport can follow.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let providers: MusicProviderManager
    @ObservationIgnored private var bridge: SpotifyPlayerBridge?
    @ObservationIgnored private var deviceID: String?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var startTimeout: Task<Void, Never>?
    /// Moves the clock on between Spotify's reports, which WebKit throttles in the hidden web view, so
    /// the time no longer sat at 0:00 while music played (walkthrough 2026-12-13).
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var tickerID: UUID?
    @ObservationIgnored private var lastReport = Date()

    init(providers: MusicProviderManager) {
        self.providers = providers
    }

    /// Starts `request` on Totality's Spotify device, connecting first if needed.
    func play(_ request: SpotifyPlaybackRequest) {
        self.request = request
        problem = nil
        track = nil
        isPlaying = false
        stopTicking()
        position = 0
        duration = 0
        if bridge == nil {
            status = .connecting
            let bridge = SpotifyPlayerBridge(player: self, providers: providers)
            self.bridge = bridge
            bridge.attach()
        } else if deviceID != nil {
            start()
        } else {
            status = .connecting
        }
        onChange?()
    }

    /// Stops playback and forgets the request, but keeps the device connected for next time.
    func stop() {
        startTask?.cancel()
        startTimeout?.cancel()
        bridge?.run("player?.pause()")
        request = nil
        track = nil
        isPlaying = false
        stopTicking()
        problem = nil
        status = .idle
        onPlayback?(false, nil)
        onChange?()
    }

    public func togglePlay() {
        guard request != nil else { return }
        if track == nil {
            if status != .starting, deviceID != nil { start() }
            return
        }
        bridge?.run("player?.togglePlay()")
    }

    public func pause() {
        guard isPlaying else { return }
        bridge?.run("player?.pause()")
    }

    public func next() {
        guard canNext else { return }
        bridge?.run("player?.nextTrack()")
    }

    public func previous() {
        guard canPrevious else { return }
        bridge?.run("player?.previousTrack()")
    }

    public func seek(toProgress fraction: Double) {
        guard canSeek, duration > 0 else { return }
        let target = min(1, max(0, fraction)) * duration
        position = target
        lastReport = Date()
        bridge?.run("player?.seek(\(Int(target * 1000)))")
    }

    // MARK: Bridge events

    fileprivate func deviceReady(_ id: String) {
        deviceID = id
        if request != nil, track == nil, status != .starting { start() }
    }

    fileprivate func deviceLost() {
        deviceID = nil
        isPlaying = false
        stopTicking()
        if request != nil {
            status = .failed
            problem = "Spotify disconnected this playback device."
        }
        onPlayback?(false, nil)
        onChange?()
    }

    fileprivate func report(_ problem: String) {
        guard request != nil else { return }
        startTimeout?.cancel()
        self.problem = problem
        if track == nil { status = .failed }
        onChange?()
    }

    fileprivate func stateChanged(_ state: [String: Any]?) {
        guard request != nil else { return }
        guard let state else {
            track = nil
            isPlaying = false
            stopTicking()
            onPlayback?(false, nil)
            onChange?()
            return
        }
        startTimeout?.cancel()
        let current = state["track"] as? [String: Any]
        let reported = current.flatMap { info -> SpotifyCurrentTrack? in
            guard let uri = info["uri"] as? String else { return nil }
            return SpotifyCurrentTrack(
                uri: uri,
                title: info["name"] as? String ?? "",
                artists: info["artists"] as? String ?? "",
                album: info["album"] as? String ?? "",
                artwork: (info["image"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            )
        }
        if reported?.uri != track?.uri { onPlayback?(false, nil) }
        track = reported
        isPlaying = state["playing"] as? Bool ?? false
        position = (state["position"] as? Double ?? 0) / 1000
        duration = (state["duration"] as? Double ?? 0) / 1000
        canPrevious = state["canPrevious"] as? Bool ?? false
        canNext = state["canNext"] as? Bool ?? false
        canSeek = state["canSeek"] as? Bool ?? false
        status = .active
        if isPlaying { problem = nil }
        lastReport = Date()
        keepTicking()
        onPlayback?(isPlaying, position)
        onChange?()
    }

    fileprivate func positionChanged(_ milliseconds: Double) {
        guard request != nil, track != nil else { return }
        let next = milliseconds / 1000
        // Moving forward by about the time since the last report means it's playing, whatever an earlier
        // autoplay notice said. A bigger jump is a seek, which says nothing about playing.
        let since = Date().timeIntervalSince(lastReport)
        if next > position + 0.25, next - position <= since + 2 {
            isPlaying = true
            problem = nil
        }
        position = next
        lastReport = Date()
        keepTicking()
        onPlayback?(isPlaying, position)
        onChange?()
    }

    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    private func keepTicking() {
        guard isPlaying else { return stopTicking() }
        guard ticker == nil else { return }
        let id = UUID()
        tickerID = id
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.isPlaying, self.request != nil else { break }
                let since = Date().timeIntervalSince(self.lastReport)
                guard since >= 0.9 else { continue }
                let limit = self.duration > 0 ? self.duration : .greatestFiniteMagnitude
                self.position = min(limit, self.position + 1)
                self.onChange?()
            }
            // Only the loop that still owns the slot clears it, never a newer one.
            if self?.tickerID == id { self?.ticker = nil }
        }
    }

    private func start() {
        guard let request, let deviceID else { return }
        status = .starting
        problem = nil
        startTask?.cancel()
        startTask = Task { [weak self, providers] in
            do {
                switch request.source {
                case .tracks(let uris): try await providers.startSpotifyPlayback(uris: uris, deviceID: deviceID)
                case .playlist(let playlist): try await providers.startSpotifyPlayback(playlist: playlist, deviceID: deviceID)
                }
                try Task.checkCancellation()
                self?.waitForStart(request.id)
            } catch is CancellationError {
            } catch {
                guard let self, self.request?.id == request.id else { return }
                self.status = .failed
                self.problem = error.localizedDescription
                self.onChange?()
            }
        }
        onChange?()
    }

    private func waitForStart(_ id: UUID) {
        startTimeout?.cancel()
        startTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.request?.id == id, self.track == nil else { return }
            self.status = .failed
            self.problem = "Spotify didn’t confirm playback. Try again or open it in Spotify."
            self.onChange?()
        }
    }

    // MARK: Page

    fileprivate static let origin = URL(string: "https://app.usetotality.com/")!

    /// Runs inside Spotify's player frame only. It takes the track details from Totality's page and
    /// sets that frame's media session, which is the one the Lock Screen and Control Center show, and
    /// sends the Lock Screen's buttons back up. It accepts messages from Totality's page alone.
    fileprivate static let frameScript = """
    (() => {
      if (window.top === window || location.origin !== 'https://sdk.scdn.co' || !('mediaSession' in navigator)) return;
      const parentOrigin = 'https://app.usetotality.com';
      const session = navigator.mediaSession;
      const send = (action, extra = {}) => window.parent.postMessage({totalitySessionAction: action, ...extra}, parentOrigin);
      let installed = false;
      function install() {
        if (installed) return;
        installed = true;
        const set = (action, handler) => { try { session.setActionHandler(action, handler); } catch {} };
        set('play', () => send('play'));
        set('pause', () => send('pause'));
        set('previoustrack', () => send('previoustrack'));
        set('nexttrack', () => send('nexttrack'));
        set('seekbackward', null);
        set('seekforward', null);
        set('seekto', details => send('seekto', {seekTime: details.seekTime}));
      }
      window.addEventListener('message', event => {
        if (event.source !== window.parent || event.origin !== parentOrigin || !('totalityNowPlaying' in (event.data ?? {}))) return;
        const info = event.data.totalityNowPlaying;
        install();
        if (!info?.track) { session.metadata = null; session.playbackState = 'none'; return; }
        const t = info.track;
        if (!session.metadata || session.metadata.title !== t.name || session.metadata.artist !== t.artists) {
          session.metadata = new MediaMetadata({
            title: t.name, artist: t.artists, album: t.album,
            artwork: t.image ? [{src: t.image, sizes: '640x640'}] : []
          });
        }
        session.playbackState = info.playing ? 'playing' : 'paused';
        try {
          session.setPositionState({
            duration: Math.max(info.duration, info.position, 1) / 1000,
            position: Math.min(info.position, Math.max(info.duration, 1)) / 1000,
            playbackRate: 1
          });
        } catch {}
      });
    })();
    """
    fileprivate static let page = """
    <!doctype html><html lang="en"><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://sdk.scdn.co; connect-src https://*.spotify.com https://*.scdn.co wss://*.spotify.com; frame-src https://sdk.scdn.co https://*.spotify.com; img-src https:; media-src https: blob:; worker-src blob:;">
    <script>
      const notify = (event, extra = {}) => window.webkit.messageHandlers.spotifyPlayer.postMessage({event, ...extra});
      let player, state, tokenCallbacks = [];
      function supplyToken(token) {
        const callbacks = tokenCallbacks;
        tokenCallbacks = [];
        callbacks.forEach(callback => callback(token));
      }
      function describe(value) {
        if (!value) return null;
        const current = value.track_window?.current_track;
        const images = current?.album?.images ?? [];
        const image = images.slice().sort((a, b) => (b.width ?? 0) - (a.width ?? 0))[0]?.url ?? '';
        return {
          playing: !value.paused,
          position: value.position ?? 0,
          duration: value.duration ?? 0,
          canPrevious: value.disallows?.skipping_prev !== true,
          canNext: value.disallows?.skipping_next !== true,
          canSeek: value.disallows?.seeking !== true,
          track: current ? {
            uri: current.uri ?? '',
            name: current.name ?? '',
            artists: (current.artists ?? []).map(artist => artist.name).join(', '),
            album: current.album?.name ?? '',
            image
          } : null
        };
      }
      // Spotify's audio plays inside its own frame, and the Lock Screen reads that frame's media
      // session, so the details are passed down to it as well (owner, 2026-12-06: still blank).
      const sdkOrigin = 'https://sdk.scdn.co';
      function forwardSession(info) {
        document.querySelectorAll('iframe').forEach(frame => {
          try {
            if (new URL(frame.src).origin === sdkOrigin) frame.contentWindow?.postMessage({totalityNowPlaying: info ?? null}, sdkOrigin);
          } catch {}
        });
      }
      window.addEventListener('message', event => {
        if (event.origin !== sdkOrigin) return;
        const action = event.data?.totalitySessionAction;
        if (action === 'play') player?.resume();
        else if (action === 'pause') player?.pause();
        else if (action === 'previoustrack') player?.previousTrack();
        else if (action === 'nexttrack') player?.nextTrack();
        else if (action === 'seekto' && Number.isFinite(event.data.seekTime)) player?.seek(Math.round(event.data.seekTime * 1000));
      });
      function updateSession(info) {
        forwardSession(info);
        if (!('mediaSession' in navigator)) return;
        const session = navigator.mediaSession;
        if (!info?.track) { session.metadata = null; session.playbackState = 'none'; return; }
        session.metadata = new MediaMetadata({
          title: info.track.name, artist: info.track.artists, album: info.track.album,
          artwork: info.track.image ? [{src: info.track.image, sizes: '640x640'}] : []
        });
        session.playbackState = info.playing ? 'playing' : 'paused';
        try {
          session.setPositionState({
            duration: Math.max(info.duration, info.position, 1) / 1000,
            position: Math.min(info.position, Math.max(info.duration, 1)) / 1000,
            playbackRate: 1
          });
        } catch {}
      }
      function installSessionActions() {
        if (!('mediaSession' in navigator)) return;
        const session = navigator.mediaSession;
        const set = (action, handler) => { try { session.setActionHandler(action, handler); } catch {} };
        set('play', () => player?.resume());
        set('pause', () => player?.pause());
        set('previoustrack', () => player?.previousTrack());
        set('nexttrack', () => player?.nextTrack());
        set('seekbackward', null);
        set('seekforward', null);
        set('seekto', details => player?.seek(Math.round(details.seekTime * 1000)));
      }
      function report(value) {
        state = value;
        const info = describe(value);
        updateSession(info);
        notify('state', {state: JSON.stringify(info)});
      }
      window.onSpotifyWebPlaybackSDKReady = () => {
        player = new Spotify.Player({
          name: 'Totality',
          getOAuthToken: callback => {
            tokenCallbacks.push(callback);
            if (tokenCallbacks.length === 1) notify('token');
          }
        });
        player.addListener('ready', ({device_id}) => notify('ready', {device: device_id}));
        player.addListener('not_ready', () => { report(null); notify('disconnected'); });
        player.addListener('player_state_changed', report);
        player.addListener('initialization_error', () => notify('unsupported'));
        player.addListener('authentication_error', () => notify('authentication'));
        player.addListener('account_error', () => notify('premium'));
        player.addListener('playback_error', () => notify('playback'));
        player.addListener('autoplay_failed', () => notify('autoplay'));
        installSessionActions();
        player.connect().then(connected => { if (!connected) notify('unsupported'); }).catch(() => notify('unsupported'));
      };
      let reading = false;
      setInterval(async () => {
        if (!player || !state || state.paused || reading) return;
        reading = true;
        try {
          const now = await player.getCurrentState();
          if (now && now.track_window?.current_track?.uri === state.track_window?.current_track?.uri) {
            state = now;
            updateSession(describe(now));
            notify('position', {position: String(now.position)});
          } else if (now) {
            // The track changed without a state event: send the whole state so title and artwork follow.
            report(now);
          }
        } catch {} finally { reading = false; }
      }, 1000);
    </script>
    <script src="https://sdk.scdn.co/spotify-player.js" onerror="notify('unsupported')"></script>
    </html>
    """
}

/// Owns the hidden web view and passes messages between it and `SpotifyPlayer`.
@MainActor
private final class SpotifyPlayerBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var player: SpotifyPlayer?
    let providers: MusicProviderManager
    private var webView: WKWebView?
    private var tokenRequest: Task<Void, Never>?

    init(player: SpotifyPlayer, providers: MusicProviderManager) {
        self.player = player
        self.providers = providers
    }

    func attach() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        // Playback always starts from a tap in Totality's own controls.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #endif
        configuration.userContentController.add(WeakMessageHandler(self), name: "spotifyPlayer")
        configuration.userContentController.addUserScript(WKUserScript(
            source: SpotifyPlayer.frameScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        view.navigationDelegate = self
        #if os(iOS)
        // WebKit suspends pages that aren't in a window, so the player sits invisibly in the app's window.
        view.isUserInteractionEnabled = false
        view.alpha = 0.01
        view.accessibilityElementsHidden = true
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .insertSubview(view, at: 0)
        #endif
        webView = view
        view.loadHTMLString(SpotifyPlayer.page, baseURL: SpotifyPlayer.origin)
    }

    func run(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame else { return .cancel }
        guard frame.isMainFrame else { return .allow }
        guard let url = action.request.url,
              url == SpotifyPlayer.origin || url.absoluteString == "about:blank" else { return .cancel }
        return .allow
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === webView,
              let body = message.body as? [String: String], let player else { return }
        switch body["event"] {
        case "token":
            guard tokenRequest == nil else { return }
            tokenRequest = Task {
                defer { tokenRequest = nil }
                do {
                    let token = try await providers.spotifyStreamingAccessToken()
                    _ = try await webView?.callAsyncJavaScript(
                        "supplyToken(token)", arguments: ["token": token], in: nil, contentWorld: .page
                    )
                } catch {
                    player.report(error.localizedDescription)
                }
            }
        case "ready":
            guard let device = body["device"], !device.isEmpty, device.count <= 128 else { return }
            player.deviceReady(device)
        case "state":
            let decoded = body["state"].flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            player.stateChanged(decoded)
        case "position":
            if let value = body["position"].flatMap(Double.init), value.isFinite, value >= 0 {
                player.positionChanged(value)
            }
        case "disconnected": player.deviceLost()
        case "premium": player.report("Spotify Premium is required for in-app playback.")
        case "authentication": player.report("Reconnect Spotify in Music settings and allow in-app playback.")
        case "unsupported": player.report("Spotify couldn’t start its player on this iPhone.")
        case "playback": player.report("Spotify couldn’t play this track. Try another one.")
        case "autoplay": player.report("Tap play to start.")
        default: break
        }
    }
}

/// Keeps WebKit's strong hold on the message handler from keeping the bridge alive.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
