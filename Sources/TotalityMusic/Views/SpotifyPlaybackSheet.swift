import SwiftUI
import TotalityUI
import WebKit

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
}

struct SpotifyPlaybackSheet: View {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updatePlaying: (Bool, TimeInterval?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    AsyncImage(url: playback.artwork) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: "waveform")
                                .font(.system(size: 36, weight: .medium))
                                .foregroundStyle(theme.accent.color)
                        }
                    }
                    .frame(width: 92, height: 92)
                    .background(theme.highlight.color)
                    .clipShape(.rect(cornerRadius: 24))
                    .accessibilityHidden(true)

                    VStack(spacing: 5) {
                        Text(playback.title).font(.title2.weight(.semibold))
                        if !playback.subtitle.isEmpty && playback.subtitle.caseInsensitiveCompare("Spotify") != .orderedSame {
                            Text(playback.subtitle).font(Typeface.caption).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.center)

                    SpotifyPlaybackWebView(playback: playback, providers: providers, updatePlaying: updatePlaying) { problem = $0 }
                        .frame(height: 156)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .clipShape(.rect(cornerRadius: 24))

                    if let problem {
                        VStack(spacing: 10) {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            if let url = playback.spotifyURL {
                                Link(destination: url) {
                                    Label("Open in Spotify", systemImage: "arrow.up.right")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                .frame(maxWidth: 420)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(Backdrop())
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.accent.color)
            .navigationTitle("Spotify")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

@MainActor
private final class SpotifyPlaybackBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updatePlaying: (Bool, TimeInterval?) -> Void
    let updateProblem: (String?) -> Void
    weak var webView: WKWebView?
    private var start: Task<Void, Never>?
    private var tokenRequest: Task<Void, Never>?
    private var disposed = false

    init(playback: SpotifyPlaybackRequest, providers: MusicProviderManager, updatePlaying: @escaping (Bool, TimeInterval?) -> Void, updateProblem: @escaping (String?) -> Void) {
        self.playback = playback
        self.providers = providers
        self.updatePlaying = updatePlaying
        self.updateProblem = updateProblem
    }

    func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.userContentController.add(self, name: "spotifyPlayer")
        let view = WKWebView(frame: .zero, configuration: configuration)
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        #endif
        view.underPageBackgroundColor = .clear
        view.navigationDelegate = self
        webView = view
        view.loadHTMLString(Self.page, baseURL: Self.origin)
        return view
    }

    func dispose() {
        disposed = true
        start?.cancel()
        tokenRequest?.cancel()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "spotifyPlayer")
        webView?.evaluateJavaScript("player?.disconnect()")
        webView?.stopLoading()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame else { return .cancel }
        guard frame.isMainFrame else { return .allow }
        guard let url = action.request.url,
              url == Self.origin || url.absoluteString == "about:blank" else { return .cancel }
        return .allow
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !disposed, message.frameInfo.isMainFrame, message.webView === webView,
              let body = message.body as? [String: String] else { return }
        switch body["event"] {
        case "token":
            guard tokenRequest == nil else { return }
            tokenRequest = Task {
                defer { tokenRequest = nil }
                do {
                    let token = try await providers.spotifyStreamingAccessToken()
                    try Task.checkCancellation()
                    _ = try await webView?.callAsyncJavaScript(
                        "supplyToken(token)", arguments: ["token": token], in: nil, contentWorld: .page
                    )
                } catch {
                    if !disposed { updateProblem(error.localizedDescription) }
                }
            }
        case "play":
            guard start == nil, let device = body["device"], !device.isEmpty, device.count <= 128 else { return }
            start = Task {
                defer { start = nil }
                updateProblem(nil)
                do {
                    switch playback.source {
                    case .tracks(let uris): try await providers.startSpotifyPlayback(uris: uris, deviceID: device)
                    case .playlist(let playlist): try await providers.startSpotifyPlayback(playlist: playlist, deviceID: device)
                    }
                    try Task.checkCancellation()
                    webView?.evaluateJavaScript("finishStart(true)", completionHandler: nil)
                } catch {
                    if !disposed {
                        webView?.evaluateJavaScript("finishStart(false)", completionHandler: nil)
                        updateProblem(error.localizedDescription)
                    }
                }
            }
        case "start_timeout": updateProblem("Spotify didn’t confirm playback. Try again or open the selection in Spotify.")
        case "disconnected": updateProblem("Spotify disconnected this playback device.")
        case "playing":
            let position = body["position"].flatMap { Double($0) }.map { $0 / 1000 }
            updatePlaying(body["value"] == "true", position)
        case "clear": updateProblem(nil)
        case "premium": updateProblem("Spotify Premium is required for in-app playback.")
        case "authentication": updateProblem("Reconnect Spotify in Music settings and allow in-app playback.")
        case "unsupported": updateProblem("Spotify couldn’t initialize playback in this iOS web view.")
        case "playback": updateProblem("Spotify couldn’t play this track. Try again.")
        default: break
        }
    }

    private static let origin = URL(string: "https://app.usetotality.com/")!
    private static var page: String {
        let theme = Theme.current
        func css(_ color: ColorToken) -> String { String(format: "#%06X", color.hex) }
        return """
    <!doctype html><html lang="en"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://sdk.scdn.co; style-src 'unsafe-inline'; connect-src https://*.spotify.com https://*.scdn.co wss://*.spotify.com; frame-src https://sdk.scdn.co https://*.spotify.com; media-src https: blob:; worker-src blob:;">
    <style>
    :root { color-scheme: light dark; font: 14px -apple-system, system-ui; }
    body { margin: 0; background: transparent; color: \(css(theme.textPrimary)); }
    main { display: grid; justify-items: center; gap: 8px; padding: 14px 16px; }
    #status { max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #controls { display: flex; align-items: center; justify-content: center; gap: 18px; }
    button { width: 44px; height: 44px; border: 0; border-radius: 50%;
        background: transparent; color: \(css(theme.textPrimary)); display: grid; place-items: center; }
    button:disabled { opacity: 0.32; }
    button svg { width: 22px; height: 22px; fill: currentColor; }
    #play { width: 52px; height: 52px; background: \(css(theme.accent)); color: \(css(theme.accentOn)); }
    #seek { width: 100%; margin: 0; height: 24px; accent-color: \(css(theme.accent)); }
    [hidden] { display: none !important; }
    </style>
    <main>
      <output id="status" role="status">Connecting to Spotify…</output>
      <div id="controls">
        <button id="previous" type="button" aria-label="Previous track" disabled>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5h2v14H5zm14 0v14L8 12z"/></svg>
        </button>
        <button id="play" type="button" aria-label="Play" disabled>
          <svg id="play-icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4l14 8-14 8z"/></svg>
          <svg id="pause-icon" viewBox="0 0 24 24" aria-hidden="true" hidden><path d="M6 4h4v16H6zm8 0h4v16h-4z"/></svg>
        </button>
        <button id="next" type="button" aria-label="Next track" disabled>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 5h2v14h-2zM5 5l11 7-11 7z"/></svg>
        </button>
      </div>
      <input id="seek" type="range" aria-label="Playback position" min="0" max="1" value="0" disabled hidden>
    </main>
    <script>
      const notify = (event, extra = {}) => window.webkit.messageHandlers.spotifyPlayer.postMessage({event, ...extra});
      const status = document.getElementById('status');
      const play = document.getElementById('play');
      const previous = document.getElementById('previous');
      const next = document.getElementById('next');
      const seek = document.getElementById('seek');
      let player, device, state, startTimer, tokenCallbacks = [];
      function supplyToken(token) {
        const callbacks = tokenCallbacks;
        tokenCallbacks = [];
        callbacks.forEach(callback => callback(token));
      }
      window.onSpotifyWebPlaybackSDKReady = () => {
        player = new Spotify.Player({
          name: 'Totality',
          getOAuthToken: callback => {
            tokenCallbacks.push(callback);
            if (tokenCallbacks.length === 1) notify('token');
          }
        });
        player.addListener('ready', ({device_id}) => {
          device = device_id;
          status.value = 'Ready to play';
          play.disabled = false;
        });
        player.addListener('not_ready', () => {
          device = null;
          updateState(null);
          play.disabled = true;
          clearTimeout(startTimer);
          status.value = 'Spotify player disconnected';
          notify('disconnected');
          notify('playing', {value: 'false'});
        });
        player.addListener('player_state_changed', updateState);
        player.addListener('initialization_error', () => notify('unsupported'));
        player.addListener('authentication_error', () => notify('authentication'));
        player.addListener('account_error', () => notify('premium'));
        player.addListener('playback_error', () => notify('playback'));
        player.addListener('autoplay_failed', () => { status.value = 'Tap Play to start audio'; });
        player.connect().then(connected => { if (!connected) notify('unsupported'); }).catch(() => notify('unsupported'));
      };
      let pendingSeek;
      function reportPosition(value) {
        const playing = Boolean(value && !value.paused);
        const position = !pendingSeek && value ? {position: String(value.position)} : {};
        notify('playing', {value: String(playing), ...position});
      }
      function updateState(value) {
        if (state?.track_window.current_track.uri !== value?.track_window.current_track.uri) {
          notify('playing', {value: 'false'});
        }
        state = value;
        const playing = Boolean(value && !value.paused);
        reportPosition(value);
        if (playing) notify('clear');
        play.setAttribute('aria-label', playing ? 'Pause' : 'Play');
        document.getElementById('play-icon').toggleAttribute('hidden', playing);
        document.getElementById('pause-icon').toggleAttribute('hidden', !playing);
        seek.hidden = !value;
        previous.disabled = !value || value.disallows?.skipping_prev === true;
        next.disabled = !value || value.disallows?.skipping_next === true;
        seek.disabled = !value || value.disallows?.seeking === true;
        if (!value) return;
        clearTimeout(startTimer);
        play.disabled = !device;
        status.value = value.track_window.current_track.name;
        seek.max = value.duration || 1;
        if (document.activeElement !== seek) seek.value = value.position;
      }
      function finishStart(accepted) {
        clearTimeout(startTimer);
        play.disabled = !device || (accepted && !state);
        if (state || !device) return;
        status.value = accepted ? 'Starting playback…' : 'Playback could not start';
        if (accepted) {
          startTimer = setTimeout(() => {
            if (state || !device) return;
            play.disabled = false;
            status.value = 'Waiting for Spotify timed out';
            notify('start_timeout');
          }, 8000);
        }
      }
      play.onclick = async () => {
        try {
          await player.activateElement();
          if (state) {
            notify('clear');
            await player.togglePlay();
          }
          else if (device) {
            play.disabled = true;
            status.value = 'Starting playback…';
            notify('play', {device});
          }
        } catch { notify('playback'); }
      };
      previous.onclick = () => player.previousTrack().catch(() => notify('playback'));
      next.onclick = () => player.nextTrack().catch(() => notify('playback'));
      seek.onchange = async () => {
        const request = Symbol();
        pendingSeek = request;
        reportPosition(state);
        try { await player.seek(Number(seek.value)); }
        catch { notify('playback'); }
        finally { if (pendingSeek === request) pendingSeek = null; }
      };
      let readingPosition = false;
      setInterval(async () => {
        const current = state;
        if (!current || current.paused || readingPosition || pendingSeek) return;
        readingPosition = true;
        try {
          const reported = await player.getCurrentState();
          if (state === current && reported && !pendingSeek &&
              reported.track_window.current_track.uri === current.track_window.current_track.uri) {
            reportPosition(reported);
            if (document.activeElement !== seek) seek.value = reported.position;
          }
        } catch {
          // Keep the last confirmed position until the player can report again.
        } finally {
          readingPosition = false;
        }
      }, 1000);
    </script>
    <script src="https://sdk.scdn.co/spotify-player.js" onerror="notify('unsupported')"></script>
    </html>
    """
    }
}

#if os(iOS)
private struct SpotifyPlaybackWebView: UIViewRepresentable {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updatePlaying: (Bool, TimeInterval?) -> Void
    let updateProblem: (String?) -> Void

    func makeCoordinator() -> SpotifyPlaybackBridge {
        SpotifyPlaybackBridge(playback: playback, providers: providers, updatePlaying: updatePlaying, updateProblem: updateProblem)
    }

    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: SpotifyPlaybackBridge) { coordinator.dispose() }
}
#else
private struct SpotifyPlaybackWebView: NSViewRepresentable {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updatePlaying: (Bool, TimeInterval?) -> Void
    let updateProblem: (String?) -> Void

    func makeCoordinator() -> SpotifyPlaybackBridge {
        SpotifyPlaybackBridge(playback: playback, providers: providers, updatePlaying: updatePlaying, updateProblem: updateProblem)
    }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: SpotifyPlaybackBridge) { coordinator.dispose() }
}
#endif
