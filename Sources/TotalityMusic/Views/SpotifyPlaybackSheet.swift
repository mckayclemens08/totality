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
}

struct SpotifyPlaybackSheet: View {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(playback.title).font(Typeface.headline)
                if !playback.subtitle.isEmpty && playback.subtitle.caseInsensitiveCompare("Spotify") != .orderedSame {
                    Text(playback.subtitle).font(Typeface.caption).foregroundStyle(.secondary)
                }
                if let problem {
                    Text(problem).foregroundStyle(.secondary)
                }
                SpotifyPlaybackWebView(playback: playback, providers: providers) { problem = $0 }
                    .frame(height: 150)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding()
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
    let updateProblem: (String?) -> Void
    weak var webView: WKWebView?
    private var start: Task<Void, Never>?
    private var tokenRequest: Task<Void, Never>?
    private var disposed = false

    init(playback: SpotifyPlaybackRequest, providers: MusicProviderManager, updateProblem: @escaping (String?) -> Void) {
        self.playback = playback
        self.providers = providers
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
        case "premium": updateProblem("Spotify Premium is required for in-app playback.")
        case "authentication": updateProblem("Reconnect Spotify in Music settings and allow in-app playback.")
        case "unsupported": updateProblem("Spotify couldn’t initialize playback in this iOS web view.")
        case "playback": updateProblem("Spotify couldn’t play this track. Try again.")
        default: break
        }
    }

    private static let origin = URL(string: "https://app.usetotality.com/")!
    private static let page = """
    <!doctype html><html lang="en"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://sdk.scdn.co; style-src 'unsafe-inline'; connect-src https://*.spotify.com https://*.scdn.co wss://*.spotify.com; frame-src https://sdk.scdn.co https://*.spotify.com; media-src https: blob:; worker-src blob:;">
    <style>
    :root { color-scheme: light dark; font: 17px -apple-system, system-ui; }
    body { margin: 12px 0; }
    button { padding: 12px 18px; border-radius: 12px; border: 1px solid GrayText; font: inherit; }
    main { display: grid; gap: 14px; }
    #controls { display: flex; flex-wrap: wrap; gap: 8px; }
    #seek { width: 95%; }
    </style>
    <main>
      <output id="status" role="status">Connecting to Spotify…</output>
      <div id="controls">
        <button id="previous" type="button" disabled>Previous</button>
        <button id="play" type="button" disabled>Play</button>
        <button id="next" type="button" disabled>Next</button>
      </div>
      <input id="seek" type="range" aria-label="Playback position" min="0" max="1" value="0" disabled>
    </main>
    <script>
      const notify = (event, extra = {}) => window.webkit.messageHandlers.spotifyPlayer.postMessage({event, ...extra});
      const status = document.getElementById('status');
      const play = document.getElementById('play');
      const previous = document.getElementById('previous');
      const next = document.getElementById('next');
      const seek = document.getElementById('seek');
      let player, device, state, tokenCallbacks = [];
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
          status.value = 'Ready to play in Totality';
          play.disabled = false;
        });
        player.addListener('not_ready', () => {
          device = null;
          state = null;
          play.disabled = true;
          status.value = 'Spotify player disconnected';
        });
        player.addListener('player_state_changed', updateState);
        player.addListener('initialization_error', () => notify('unsupported'));
        player.addListener('authentication_error', () => notify('authentication'));
        player.addListener('account_error', () => notify('premium'));
        player.addListener('playback_error', () => notify('playback'));
        player.addListener('autoplay_failed', () => { status.value = 'Tap Play to start audio'; });
        player.connect().then(connected => { if (!connected) notify('unsupported'); }).catch(() => notify('unsupported'));
      };
      function updateState(value) {
        state = value;
        play.textContent = value && !value.paused ? 'Pause' : 'Play';
        previous.disabled = !value || value.disallows?.skipping_prev === true;
        next.disabled = !value || value.disallows?.skipping_next === true;
        seek.disabled = !value || value.disallows?.seeking === true;
        if (!value) return;
        status.value = value.track_window.current_track.name;
        seek.max = value.duration || 1;
        if (document.activeElement !== seek) seek.value = value.position;
      }
      function finishStart(accepted) {
        play.disabled = !device;
        if (!state) status.value = accepted ? 'Starting playback…' : 'Playback could not start';
      }
      play.onclick = async () => {
        try {
          await player.activateElement();
          if (state) await player.togglePlay();
          else if (device) {
            play.disabled = true;
            status.value = 'Starting playback…';
            notify('play', {device});
          }
        } catch { notify('playback'); }
      };
      previous.onclick = () => player.previousTrack().catch(() => notify('playback'));
      next.onclick = () => player.nextTrack().catch(() => notify('playback'));
      seek.onchange = () => player.seek(Number(seek.value)).catch(() => notify('playback'));
      setInterval(() => {
        if (state && !state.paused && document.activeElement !== seek) {
          seek.value = Math.min(Number(seek.value) + 1000, Number(seek.max));
        }
      }, 1000);
    </script>
    <script src="https://sdk.scdn.co/spotify-player.js" onerror="notify('unsupported')"></script>
    </html>
    """
}

#if os(iOS)
private struct SpotifyPlaybackWebView: UIViewRepresentable {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updateProblem: (String?) -> Void

    func makeCoordinator() -> SpotifyPlaybackBridge {
        SpotifyPlaybackBridge(playback: playback, providers: providers, updateProblem: updateProblem)
    }

    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: SpotifyPlaybackBridge) { coordinator.dispose() }
}
#else
private struct SpotifyPlaybackWebView: NSViewRepresentable {
    let playback: SpotifyPlaybackRequest
    let providers: MusicProviderManager
    let updateProblem: (String?) -> Void

    func makeCoordinator() -> SpotifyPlaybackBridge {
        SpotifyPlaybackBridge(playback: playback, providers: providers, updateProblem: updateProblem)
    }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: SpotifyPlaybackBridge) { coordinator.dispose() }
}
#endif
