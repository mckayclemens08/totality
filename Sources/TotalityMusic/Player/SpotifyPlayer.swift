import Foundation
import Observation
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

/// Plays Spotify through the person's own Spotify app (Spotify Connect). Spotify's web player can't play on
/// iPhone, so Totality asks Spotify to play on this phone's Spotify app (never a speaker or computer it
/// wasn't asked to use) and shows what it's playing; every
/// control on screen is native. If Spotify isn't running, Totality opens it once so it can start, and
/// carries on when the person comes back (owner's choice, 2026-12-15).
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
    /// Set while Totality is waiting for the Spotify app it opened to come up.
    public private(set) var openedSpotify = false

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
    /// Opens the Spotify app. Set by the app; tests leave it doing nothing.
    @ObservationIgnored var openSpotifyApp: @MainActor () async -> Bool = {
        #if canImport(UIKit)
        guard let url = URL(string: "spotify:") else { return false }
        return await UIApplication.shared.open(url)
        #else
        return false
        #endif
    }

    @ObservationIgnored private let providers: MusicProviderManager
    @ObservationIgnored private var deviceID: String?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var tickerID: UUID?
    @ObservationIgnored private var lastReport = Date()
    /// After a control is pressed, Spotify's report can lag a moment; until then the screen keeps the press.
    @ObservationIgnored private var holdUntil = Date.distantPast
    /// Until Spotify reports the song, a start that never shows up fails here instead of spinning forever.
    @ObservationIgnored private var startDeadline: Date?
    @ObservationIgnored private var failedRefreshes = 0
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    /// Set once Totality has started something in Spotify, so stopping always pauses it, even if a later
    /// start failed while the earlier song kept playing.
    @ObservationIgnored private var ownsPlayback = false
    @ObservationIgnored private var lastCommand: Task<Void, Never>?
    /// Each look at Spotify gets a number; an older reply that comes back after a newer one is dropped.
    @ObservationIgnored private var refreshNumber = 0
    @ObservationIgnored private var toggleGeneration = 0

    init(providers: MusicProviderManager) {
        self.providers = providers
    }

    /// Starts `request` on the person's Spotify app, opening Spotify first if it isn't running.
    func play(_ request: SpotifyPlaybackRequest) {
        seekTask?.cancel()
        watcher?.cancel()
        canPrevious = false
        canNext = false
        canSeek = false
        self.request = request
        problem = nil
        track = nil
        isPlaying = false
        stopTicking()
        position = 0
        duration = 0
        openedSpotify = false
        status = .connecting
        startTask?.cancel()
        startTask = Task { [weak self] in await self?.start(request) }
        onChange?()
    }

    private func start(_ request: SpotifyPlaybackRequest) async {
        do {
            // Only this phone's Spotify app: playing on a speaker or computer nobody picked would be a surprise.
            // An iPhone app can't read the phone's own name, so this phone is the account's only phone in
            // Spotify. With several, Totality doesn't guess which is this one.
            var morePhones = false
            func phone() async throws -> SpotifyDevice? {
                let phones = try await providers.spotifyDevices().filter { $0.type == "Smartphone" }
                morePhones = phones.count > 1
                return phones.count == 1 ? phones.first : nil
            }
            var device = try await phone()
            if morePhones {
                return fail(request, "Spotify is open on more than one phone. Play it from Spotify on this phone instead.")
            }
            if device == nil {
                // Spotify isn't running anywhere: open it so it comes up as a device, then look again for a while.
                openedSpotify = await openSpotifyApp()
                onChange?()
                guard openedSpotify else {
                    return fail(request, "Install or open the Spotify app, then try again.")
                }
                for _ in 0..<20 where device == nil {
                    try await Task.sleep(for: .seconds(1.5))
                    guard self.request?.id == request.id else { return }
                    device = try await phone()
                    if morePhones {
                        return fail(request, "Spotify is open on more than one phone. Play it from Spotify on this phone instead.")
                    }
                }
            }
            guard let device else {
                return fail(request, "Spotify didn't come up. Open Spotify, then come back and try again.")
            }
            guard self.request?.id == request.id else { return }
            deviceID = device.id
            status = .starting
            onChange?()
            // A pause from an earlier Stop goes first, so it can't land after this song starts.
            await lastCommand?.value
            guard self.request?.id == request.id else { return }
            try await providers.spotifyPlay(request.source, on: device.id)
            guard self.request?.id == request.id else {
                // Stopped while Spotify was starting it: pause what just started. A newer song replaces it anyway.
                if self.request == nil { try? await providers.spotifyCommand(.pause, on: device.id) }
                return
            }
            // Only now is what's playing Totality's to pause later.
            ownsPlayback = true
            openedSpotify = false
            isPlaying = true
            holdUntil = Date().addingTimeInterval(2)
            startDeadline = Date().addingTimeInterval(12)
            failedRefreshes = 0
            watch(request.id)
        } catch is CancellationError {
        } catch {
            fail(request, error.localizedDescription)
        }
    }

    private func fail(_ request: SpotifyPlaybackRequest, _ message: String) {
        guard self.request?.id == request.id else { return }
        // Stop following Spotify: a song already there mustn't turn this failed start back into "playing".
        watcher?.cancel()
        startDeadline = nil
        isPlaying = false
        stopTicking()
        canPrevious = false
        canNext = false
        canSeek = false
        status = .failed
        problem = message
        openedSpotify = false
        onChange?()
    }

    /// Stops playback and forgets the request.
    func stop() {
        // A start still on its way counts too: Spotify may already be playing it.
        let owned = ownsPlayback || status == .starting, device = deviceID
        let starting = startTask
        forget()
        guard owned else { return }
        let previous = lastCommand
        lastCommand = Task { [providers] in
            await previous?.value
            await starting?.value
            try? await providers.spotifyCommand(.pause, on: device)
        }
    }

    /// Stops playback and waits for Spotify to pause, for when the connection is about to be removed.
    func stopAndWait() async {
        // A start still on its way counts too: Spotify may already be playing it.
        let owned = ownsPlayback || status == .starting, device = deviceID
        let starting = startTask, pending = lastCommand
        forget()
        // Anything still on its way goes first, so a late Resume can't follow the final pause.
        await starting?.value
        await pending?.value
        if owned { try? await providers.spotifyCommand(.pause, on: device) }
    }

    private func forget() {
        startTask?.cancel()
        watcher?.cancel()
        seekTask?.cancel()
        startDeadline = nil
        ownsPlayback = false
        request = nil
        track = nil
        isPlaying = false
        stopTicking()
        problem = nil
        openedSpotify = false
        status = .idle
        onPlayback?(false, nil)
        onChange?()
    }

    /// Controls reach Spotify only once this phone is playing what was asked, never while it's still
    /// being found, when Spotify would send them to whatever device it last used.
    private var ready: Bool { status == .active && deviceID != nil }

    public func togglePlay() {
        guard request != nil else { return }
        if status == .failed, let request {
            play(request)
            return
        }
        guard ready else { return }
        isPlaying.toggle()
        isPlaying ? keepTicking() : stopTicking()
        send(isPlaying ? .resume : .pause, for: request?.id)
    }

    public func pause() {
        guard isPlaying, ready else { return }
        isPlaying = false
        stopTicking()
        send(.pause, for: request?.id)
    }

    public func next() {
        guard canNext, ready else { return }
        send(.next, for: request?.id)
    }

    public func previous() {
        guard canPrevious, ready else { return }
        send(.previous, for: request?.id)
    }

    public func seek(toProgress fraction: Double) {
        guard canSeek, ready, duration > 0 else { return }
        let target = min(1, max(0, fraction)) * duration
        position = target
        lastReport = Date()
        holdUntil = Date().addingTimeInterval(2)
        onChange?()
        // A drag moves the slider many times a second; only where it rests is sent.
        seekTask?.cancel()
        let id = request?.id
        seekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.request?.id == id else { return }
            self.send(.seek(target), for: id)
        }
    }

    /// Sends a control to Spotify. Its answer only counts while `id` is still what's playing here.
    private func send(_ command: SpotifyCommand, for id: UUID?) {
        holdUntil = Date().addingTimeInterval(2)
        onChange?()
        let device = deviceID
        let isToggle: Bool
        switch command {
        case .resume, .pause: isToggle = true
        default: isToggle = false
        }
        if isToggle { toggleGeneration += 1 }
        let generation = toggleGeneration
        let previous = lastCommand
        lastCommand = Task { [weak self, providers] in
            await previous?.value
            if isToggle, let self, self.toggleGeneration != generation { return }
            // Pressed for a song that's since been replaced: it would land on the new one.
            if let id, let self, self.request?.id != id { return }
            do {
                try await providers.spotifyCommand(command, on: device)
                guard let id else { return }
                try? await Task.sleep(for: .milliseconds(400))
                await self?.refresh(id)
            } catch {
                guard let self, let id, self.request?.id == id else { return }
                self.problem = error.localizedDescription
                self.onChange?()
            }
        }
    }

    // MARK: Following Spotify

    /// Asks Spotify what's playing every few seconds while a request is open; the clock moves on between.
    /// Left paused for a minute, it asks twice a minute instead, until something plays again.
    private func watch(_ id: UUID) {
        watcher?.cancel()
        watcher = Task { [weak self] in
            var quiet = 0
            while !Task.isCancelled {
                guard let self, self.request?.id == id else { return }
                await self.refresh(id)
                quiet = self.isPlaying ? 0 : quiet + 1
                for turn in 0..<Self.quietTurns(after: quiet) {
                    if turn > 0, self.isPlaying { break }
                    try? await Task.sleep(for: .seconds(self.isPlaying ? 3 : 6))
                    guard !Task.isCancelled else { return }
                }
            }
        }
    }

    /// How many waits go by before Spotify is asked again, after `quiet` looks in a row found nothing playing.
    static func quietTurns(after quiet: Int) -> Int { quiet > 10 ? 5 : 1 }

    /// One look at what Spotify is playing, for request `id`. A reply that comes back after another song
    /// was picked is dropped, so it can't overwrite the new one or its device.
    func refresh(_ id: UUID) async {
        guard request?.id == id else { return }
        refreshNumber += 1
        let number = refreshNumber
        do {
            let state = try await providers.spotifyState()
            guard request?.id == id, number == refreshNumber else { return }
            failedRefreshes = 0
            if let state, state.track != nil, startConfirmed(by: state) {
                apply(state)
            } else {
                nothingPlaying()
            }
        } catch {
            guard request?.id == id else { return }
            failedRefreshes += 1
            if let startDeadline, Date() > startDeadline, let request {
                self.startDeadline = nil
                return fail(request, error.localizedDescription)
            }
            // One miss is usually the network; a few in a row are worth saying.
            if failedRefreshes >= 3 {
                isPlaying = false
                stopTicking()
                problem = error.localizedDescription
                onChange?()
            }
        }
    }

    /// While starting, only the song that was asked for (or, for a playlist, anything playing) counts as
    /// started; an older paused song still showing in Spotify doesn't.
    static func belongs(_ state: SpotifyPlaybackState, to request: SpotifyPlaybackRequest) -> Bool {
        switch request.source {
        case .tracks(let uris): return state.track.map { uris.contains($0.uri) } ?? false
        case .playlist(let playlist): return state.contextURI == "spotify:playlist:\(playlist.id)"
        }
    }

    private func startConfirmed(by state: SpotifyPlaybackState) -> Bool {
        guard startDeadline != nil, let request else { return true }
        // Playing, on this phone, and the first song asked for (any song, for a playlist).
        guard state.isPlaying, state.deviceID == deviceID else { return false }
        switch request.source {
        case .tracks(let uris): return state.track?.uri == uris.first
        case .playlist(let playlist): return state.contextURI == "spotify:playlist:\(playlist.id)"
        }
    }

    /// Spotify reports nothing playing: before the song starts, wait until the deadline; after, show paused.
    private func nothingPlaying() {
        if let startDeadline {
            guard Date() > startDeadline, let request else { return }
            self.startDeadline = nil
            return fail(request, "Spotify didn't start the song. Open Spotify, then try again.")
        }
        guard isPlaying, Date() >= holdUntil else { return }
        isPlaying = false
        stopTicking()
        onPlayback?(false, position)
        onChange?()
    }

    func apply(_ state: SpotifyPlaybackState) {
        if let reported = state.deviceID, let deviceID, reported != deviceID {
            // Spotify moved it to a computer or speaker: that isn't this phone's listening, or Totality's to
            // control from here.
            startDeadline = nil
            watcher?.cancel()
            ownsPlayback = false
            isPlaying = false
            stopTicking()
            canPrevious = false
            canNext = false
            canSeek = false
            status = .failed
            problem = "Spotify moved playback to another device. Play it again here to bring it back."
            onPlayback?(false, position)
            onChange?()
            return
        }
        startDeadline = nil
        // Picked something else in Spotify itself: still shown, but no longer Totality's to pause.
        if let request, !Self.belongs(state, to: request) { ownsPlayback = false }
        let held = Date() < holdUntil
        if state.track?.uri != track?.uri { onPlayback?(false, nil) }
        track = state.track ?? track
        // Right after a press or a seek, Spotify's report can still be the old one.
        if !held {
            isPlaying = state.isPlaying
            position = state.position
        }
        duration = state.duration
        canPrevious = state.canPrevious
        canNext = state.canNext
        canSeek = state.canSeek
        status = .active
        if isPlaying { problem = nil }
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
                let limit = self.duration > 0 ? self.duration : .greatestFiniteMagnitude
                self.position = min(limit, self.position + 1)
                self.onChange?()
            }
            if self?.tickerID == id { self?.ticker = nil }
        }
    }
}
