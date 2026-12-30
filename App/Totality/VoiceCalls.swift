#if os(iOS) && canImport(MatrixRustSDK) && canImport(WebRTC)
import AVFoundation
import AudioToolbox
import CallKit
import SwiftUI
@preconcurrency import MatrixRustSDK
@preconcurrency import WebRTC
import TotalityContacts
import TotalityCore
import TotalityMessages
import TotalityUI
import UIKit

@MainActor @Observable
final class VoiceCalls {
    enum Phase: String { case dialing = "Calling…", incoming = "Incoming voice call", connecting = "Connecting…", connected = "Voice call" }
    struct Call: Identifiable {
        let id: UUID
        var chat: ChatSummary
        /// The caller's invitation. A call that came by push rings before it's here.
        var offer: String?
        var phase: Phase
        /// Whether a push brought it, so it may ring before Messages has connected.
        var pushed = false
        /// Cut off after it connected, not hung up.
        var dropped = false
        /// For the call history: who started it, when, and when it connected.
        var outgoing = false
        /// Whether the other person may have heard of a call started here.
        var invited = false
        var startedAt = Date()
        var connectedAt: Date?
    }

    /// One for the whole app: a push can bring a call before any screen exists.
    static let shared = VoiceCalls()

    /// Optional Cloudflare TURN edge endpoint and session bearer provider (D4 / GAP-04).
    /// When unconfigured or unreachable, falls back cleanly to Matrix's turnServer and direct Wi-Fi ICE.
    @ObservationIgnored private var turnEndpoint: URL?
    @ObservationIgnored private var turnAuthToken: (@Sendable () async -> String?)?
    @ObservationIgnored private var peerDelegate: CallPeerDelegate?
    @ObservationIgnored private var setupStarted = ContinuousClock.now
    @ObservationIgnored private var localDescriptionReady = false
    @ObservationIgnored private var pendingLocalCandidates: [VoiceCandidate] = []
    @ObservationIgnored private var flushingCall: UUID?
    @ObservationIgnored private var relay: (call: UUID, answer: Task<[RelayConfig], Never>)?
    @ObservationIgnored private var pendingRemoteCandidates: [UUID: [VoiceCandidate]] = [:]
    @ObservationIgnored private var remoteDescriptionSetFor: UUID?
    @ObservationIgnored private var activeRoom: Room?
    /// Highlighted call UUID when opened from a missed-call alert (Stage 1/4 carry).
    var highlightedCallID: UUID?

    func configureRelay(endpoint: URL?, authToken: (@Sendable () async -> String?)?) {
        turnEndpoint = endpoint
        turnAuthToken = authToken
    }

    private(set) var call: Call?
    private(set) var muted = false
    private(set) var speaker = false
    private(set) var isOnHold = false
    var notice: String?
    /// Whether iOS itself shows and rings calls (CallKit). Then Totality's own screen waits until one is answered.
    private(set) var usesCallKit = false
    /// People's call history while it's open, and whose it is. `save` says whether a call was kept.
    @ObservationIgnored private var history: (account: String, save: @MainActor (CallRecord) async -> Bool)?
    private var ringer: CallRinger { .shared }
    /// Calls this phone is done with, so a late or repeated push can't bring one back.
    @ObservationIgnored private var finished: [UUID: Date] = [:]
    @ObservationIgnored private var limit = RingLimit()
    @ObservationIgnored private var held = false
    /// The connection a call is keeping in sync, until it ends.
    @ObservationIgnored private var holding: MatrixMessagesService?
    private var service: MatrixMessagesService?
    private struct Watcher {
        let timeline: Timeline
        let subscription: TaskHandle
    }
    private var watchers: [String: Watcher] = [:]
    private var pending: [String: UUID] = [:]
    private var desiredRooms: Set<String> = []
    private var seen: [UUID: Date] = [:]
    private var peer: RTCPeerConnection?
    private var declining = false
    private var microphone: RTCAudioTrack?
    private var timeout: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    @ObservationIgnored private lazy var factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    /// `leaving`: the account is going, so a call goes with it. Otherwise nothing being connected yet doesn't end
    /// a call that rang before Messages opened.
    func watch(_ next: MatrixMessagesService?, chats: [ChatSummary], blocked: [String] = [], leaving: Bool = false) async {
        if next == nil, !leaving, call != nil { return }
        if leaving { reset() }
        if service !== next {
            // Messages has taken over the connection a pushed call is still waiting for.
            if service != nil || next == nil || call?.pushed != true { reset() }
            watchers.values.forEach { $0.subscription.cancel() }
            watchers.removeAll()
            pending.removeAll()
            seen.removeAll()
            notice = nil
            service = next
        }
        let direct = chats.filter(\.canLinkCalendarCall)
        desiredRooms = Set(direct.map(\.id))
        for id in Array(watchers.keys) where !isWanted(id) {
            watchers.removeValue(forKey: id)?.subscription.cancel()
        }
        // The chats may still be loading when a pushed call is up. It checks its own chat before it connects.
        if let call, !call.pushed, !desiredRooms.contains(call.chat.id) { reset() }
        guard let next else { return }
        // Asked for again, since Messages may not have loaded its own list yet.
        let refused = Set((try? await next.blocked()) ?? blocked)
        // Asking took a moment. A watch that's been replaced, or whose account has gone, has old names.
        guard !Task.isCancelled, service === next else { return }
        if !direct.isEmpty, SharedContainer.account == next.account {
            CallerBook(
                account: next.account,
                callers: Dictionary(direct.compactMap { chat in
                    chat.otherPerson.map { (chat.id, CallerBook.Caller(name: chat.title, person: $0)) }
                }, uniquingKeysWith: { first, _ in first }),
                blocked: Set(direct.filter { $0.otherPerson.map(refused.contains) ?? false }.map(\.id))
            ).save()
        }
        for chat in direct {
            guard !Task.isCancelled, service === next else { return }
            await listen(to: chat, service: next)
        }
    }

    /// Whether a room's call signals are for this phone to act on.
    private func isWanted(_ room: String) -> Bool {
        desiredRooms.contains(room) || (call?.pushed == true && call?.chat.id == room)
    }

    private func listen(to chat: ChatSummary, service next: MatrixMessagesService) async {
        guard watchers[chat.id] == nil, pending[chat.id] == nil else { return }
        let ticket = UUID()
        pending[chat.id] = ticket
        if let room = try? next.client.getRoom(roomId: chat.id),
           let timeline = try? await room.timeline() {
            let listener = VoiceTimelineListener(sender: chat.otherPerson, own: next.userID) { [weak self, weak next] events in
                Task { @MainActor in
                    guard let self, let next, self.service === next else { return }
                    for event in events {
                        await self.receive(event, chat: chat, service: next)
                    }
                }
            }
            let handle = await timeline.addListener(listener: listener)
            if service === next, isWanted(chat.id), pending[chat.id] == ticket {
                watchers[chat.id] = Watcher(timeline: timeline, subscription: handle)
            } else {
                handle.cancel()
            }
        }
        if pending[chat.id] == ticket { pending[chat.id] = nil }
    }

    // MARK: Calls by push

    /// What a push means now. Whatever it says, there's a call to report.
    func plan(for push: CallPush?, isOn: Bool) -> RingPlan {
        finished = finished.filter { $0.value.timeIntervalSinceNow > -3600 }
        return CallRules.plan(
            push, isOn: isOn, account: SharedContainer.account, registration: CallRegistration.read(), book: CallerBook.read(),
            current: call?.id, finished: Set(finished.keys)
        )
    }

    /// A push's call is ringing. Its invitation is fetched over the chat, where it's decrypted and checked.
    func rang(_ push: CallPush, caller: CallerBook.Caller?) {
        guard call == nil else { return }
        notice = nil
        seen[push.call] = Date()
        _ = limit.allows(push.call, in: push.room)
        call = Call(id: push.call, chat: ChatSummary(id: push.room, title: caller?.name ?? CallRules.unknownCaller, otherPerson: caller?.person),
                    offer: nil, phase: .incoming, pushed: true, startedAt: push.sentAt)
        expire(push.call, after: .seconds(max(5, CallRules.ringSeconds + push.sentAt.timeIntervalSinceNow)))
        Task { await fetchInvitation(push.call, for: push.registration) }
    }

    private func fetchInvitation(_ id: UUID, for registration: UUID) async {
        // Locked since it started, it can't open anything. An unlock while it rings is in time.
        var opened: MatrixMessagesService?
        while call?.id == id, opened == nil {
            // It rang before the first unlock, when this couldn't be read: it was for whoever was signed in before.
            if CallRegistration.read() != .locked, CallRegistration.current()?.id != registration {
                return end(id, .failed, log: false)
            }
            opened = await connected()
            if opened == nil { try? await Task.sleep(for: .seconds(1)) }
        }
        guard let opened, let call, call.id == id else { return }
        guard CallRegistration.current()?.isFor(registration, account: opened.account) == true else {
            return end(id, .failed, log: false)
        }
        if service == nil { service = opened }
        // Messages connected in its own way meanwhile, so the invitation is read from there.
        guard service === opened else { return await fetchInvitation(id, for: registration) }
        hold(opened)
        guard let chat = await resolve(call.chat, service: opened), self.call?.id == id else {
            // Not a chat of two with this person, or they're blocked. It stops ringing.
            if self.call?.id == id, self.call?.phase != .connected { end(id, .failed, log: false) }
            return
        }
        self.call?.chat = chat
        askForRelay(id, service: opened)
        if chat.title != call.chat.title { ringer.rename(id, to: chat) }
        // A watcher from before the push may have dropped the invitation, so it's read again from the start.
        watchers.removeValue(forKey: chat.id)?.subscription.cancel()
        await listen(to: chat, service: opened)
    }

    private func connected() async -> MatrixMessagesService? {
        if let service { return service }
        guard let account = SharedContainer.account else { return nil }
        return try? await MatrixMessagesService.openForCall(account: account)
    }

    /// The chat a pushed call is in, once it has synced to this phone, with the person this phone finds in it.
    private func resolve(_ chat: ChatSummary, service: MatrixMessagesService) async -> ChatSummary? {
        let deadline = ContinuousClock.now + .seconds(15)
        var room = try? service.client.getRoom(roomId: chat.id)
        while room == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(500))
            room = try? service.client.getRoom(roomId: chat.id)
        }
        guard let room else { return nil }
        var found = chat
        // It rang before the first unlock, and the names can be read now.
        if case .book(let book) = CallerBook.read(), book.account == service.account, let caller = book.callers[chat.id] {
            found = ChatSummary(id: chat.id, title: caller.name, otherPerson: caller.person)
        }
        if found.otherPerson == nil {
            guard let members = try? await room.members() else { return nil }
            var others: [String] = []
            while let chunk = members.nextChunk(chunkSize: 100) {
                others += chunk.filter { $0.membership == .join && $0.userId != service.userID }.map(\.userId)
            }
            guard others.count == 1 else { return nil }
            found = ChatSummary(id: chat.id, title: MessagesUsername.display(others[0]), otherPerson: others[0])
        }
        guard (try? await eligibleRoom(found, service: service)) != nil else { return nil }
        return found
    }

    /// A call that never rang here, because this phone was in another one or the push came too late.
    func missed(_ push: CallPush, caller: CallerBook.Caller?, busy: Bool) {
        missed(push.call, room: push.room, name: caller?.name ?? CallRules.unknownCaller, at: push.sentAt, busy: busy)
    }

    private func missed(_ id: UUID, room: String, name: String, at date: Date, busy: Bool) {
        guard finished[id] == nil else { return }
        finished[id] = Date()
        seen[id] = Date()
        log(CallRecord(id: id, room: room, name: name, direction: .missed, startedAt: date, duration: nil, missedWhileBusy: busy ? true : nil))
    }

    /// iOS turned the call down, such as for a Focus. It's a missed call, or one the person's Focus silences.
    func notRung(_ id: UUID) {
        guard call?.id == id else { return }
        end(id, .unanswered)
    }

    func useCallKit(_ on: Bool) {
        guard usesCallKit != on else { return }
        if call != nil { reset() }
        usesCallKit = on
    }

    func calendarEligibility(_ chat: ChatSummary, service: MatrixMessagesService) async -> CalendarCallAvailability {
        guard chat.canLinkCalendarCall, let person = chat.otherPerson else { return .unavailable }
        guard self.service === service else { return .failed }
        do {
            _ = try await eligibleRoom(chat, service: service)
            return .eligible(CalendarCallChat(id: chat.id, name: chat.title, handle: MessagesUsername.display(person)))
        } catch CallFailure.unavailable {
            return .unavailable
        } catch {
            return .failed
        }
    }

    func dialFromCalendar(
        _ chat: ChatSummary, service: MatrixMessagesService, whileCurrent: @MainActor () async -> Bool
    ) async -> CalendarCallAvailability {
        let state = await calendarEligibility(chat, service: service)
        guard case .eligible = state else { return state }
        guard await whileCurrent(), self.service === service else { return .unavailable }
        guard call == nil else { return .busy }
        if await startDial(chat, fromCalendar: true, whileCurrent: whileCurrent) { return state }
        return await whileCurrent() ? .failed : .unavailable
    }

    func dial(_ chat: ChatSummary) async {
        _ = await startDial(chat)
    }

    private func startDial(
        _ chat: ChatSummary, fromCalendar: Bool = false, whileCurrent: @MainActor () async -> Bool = { true }
    ) async -> Bool {
        guard call == nil, let asked = service else { return false }
        // iOS may stop to ask first. Nothing is ringing yet, so no clock runs and no call shows while it does.
        guard await AVAudioApplication.requestRecordPermission() else {
            notice = Self.needsMicrophone
            return false
        }
        guard call == nil, let service, service === asked else { return false }
        let id = UUID()
        call = Call(id: id, chat: chat, offer: nil, phase: .dialing, outgoing: true)
        notice = nil
        askForRelay(id, service: service)
        expire(id, after: .seconds(45))
        // Before anything else, so another call in the Phone app is asked about first.
        if usesCallKit, await !ringer.start(id, to: chat) {
            if call?.id == id {
                notice = "iOS couldn't start the call."
                reset()
            }
            return false
        }
        // Hung up while iOS was asking.
        guard call?.id == id, self.service === service else { return false }
        hold(service)
        do {
            let room = try await eligibleRoom(chat, service: service)
            try requireCurrent(id)
            activeRoom = room
            let peer = try await makePeer(id, service: service)
            let offer = try await localDescription(peer, offer: true, id: id)
            if fromCalendar { _ = try await eligibleRoom(chat, service: service) }
            guard !Task.isCancelled else { throw CallFailure.unavailable }
            // Marked before it goes: one that might have reached them still has to be ended.
            self.call?.invited = true
            try await send(.init(id: id, kind: .invite, sdp: offer), to: room, whileCurrent: whileCurrent)
            try requireCurrent(id)
            localDescriptionReady = true
            Task { await flushLocalCandidates(for: id, to: room) }
            Task {
                // Their phones ring even with Totality closed. The chat already has the invitation.
                guard await !service.ring(room: chat.id, call: id), call?.id == id, call?.phase == .dialing else { return }
                notice = "You've called them a lot just now. Try again in a few minutes."
                await hangUp(id)
            }
            return true
        } catch {
            if fromCalendar, call?.id == id { reset() }
            else { failed(id) }
            return false
        }
    }

    func answer() async {
        guard let call, call.phase == .incoming else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            if self.call?.id == call.id { notice = Self.needsMicrophone }
            await hangUp(call.id)
            return
        }
        guard self.call?.id == call.id, self.call?.phase == .incoming else { return }
        self.call?.phase = .connecting
        expire(call.id, after: .seconds(35))
        await accept(call.id)
    }

    /// Answers with this phone's side of the call. One answered before its invitation came goes on from `receive`.
    private func accept(_ id: UUID) async {
        guard let call, call.id == id, call.phase == .connecting, !call.outgoing, peer == nil, let offer = call.offer, let service else { return }
        hold(service)
        do {
            let room = try await eligibleRoom(call.chat, service: service)
            try requireCurrent(call.id)
            activeRoom = room
            let peer = try await makePeer(call.id, service: service)
            try await peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer))
            try requireCurrent(call.id)
            remoteDescriptionSetFor = call.id
            await drainRemoteCandidates(for: call.id, on: peer)
            let answer = try await localDescription(peer, offer: false, id: call.id)
            try await send(.init(id: call.id, kind: .answer, sdp: answer), to: room)
            try requireCurrent(call.id)
            localDescriptionReady = true
            Task { await flushLocalCandidates(for: call.id, to: room) }
            monitorPeer(call.id)
        } catch { failed(call.id) }
    }

    func hangUp() async {
        guard let id = call?.id else { return }
        if usesCallKit { await ringer.end(id) } else { await hangUp(id) }
    }

    func hangUp(_ id: UUID) async {
        guard let call, call.id == id else { return }
        // iOS may suspend the app the moment the call is gone, before the other person is told.
        let time = BackgroundTime("End a voice call")
        defer { time.end() }
        var matrix = self.service
        declining = call.phase == .incoming
        matrix?.holdForCall()
        reset(call.phase == .dialing ? .unanswered : .failed)
        defer { if let matrix { release(matrix) } }
        // They never heard of a call whose invitation didn't go, so there's nothing to end.
        guard !call.outgoing || call.invited else { return }
        // Declined before Messages had connected: it connects to say so.
        if matrix == nil, call.pushed {
            matrix = await connected()
            matrix?.holdForCall()
            await matrix?.syncForCall()
            if self.service == nil { self.service = matrix }
        }
        guard let service = matrix, self.service === service else { return }
        var chat = call.chat
        if chat.otherPerson == nil {
            guard let found = await resolve(chat, service: service) else { return }
            chat = found
        }
        guard let room = try? await eligibleRoom(chat, service: service),
              self.service === service else { return }
        let kind: VoiceSignal.Kind = call.phase == .incoming ? .decline : .end
        try? await send(.init(id: call.id, kind: kind, sdp: nil), to: room)
    }

    func toggleMute() {
        guard microphone != nil, let call else { return }
        if usesCallKit { ringer.mute(call.id, !muted) } else { setMuted(!muted) }
    }

    func setMuted(_ on: Bool) {
        muted = on
        applyAudio()
    }

    /// On hold neither side is heard here. iOS holds a call when the person takes one from another app.
    func setHeld(_ on: Bool) {
        held = on
        isOnHold = on
        applyAudio()
    }

    func toggleHold() {
        setHeld(!held)
    }

    private func applyAudio() {
        microphone?.isEnabled = !muted && !held
        for receiver in peer?.receivers ?? [] { receiver.track?.isEnabled = !held }
    }

    /// The lock screen's own Speaker button changes the route without asking here.
    func routeChanged() {
        guard call != nil else { return }
        speaker = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }

    func toggleSpeaker() {
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .none : .speaker)
            speaker.toggle()
        } catch { notice = "Couldn't change the audio output." }
    }

    private func receive(_ event: VoiceTimelineEvent, chat: ChatSummary, service: MatrixMessagesService) async {
        let signal = event.signal
        let timestamp = event.timestamp
        guard isWanted(chat.id), abs(timestamp.timeIntervalSinceNow) < 60 else { return }
        if event.isOwn {
            guard signal.kind == .answer || signal.kind == .decline else { return }
            seen[signal.id] = Date()
            if call?.id == signal.id, call?.chat.id == chat.id, call?.phase == .incoming {
                end(signal.id, signal.kind == .answer ? .answeredElsewhere : .declinedElsewhere, log: false)
            }
            return
        }
        guard (try? await eligibleRoom(chat, service: service)) != nil, self.service === service,
              isWanted(chat.id) else { return }
        seen = seen.filter { $0.value.timeIntervalSinceNow > -120 }
        switch signal.kind {
        case .invite:
            guard let offer = signal.sdp, validAudio(offer) else { return }
            // The push rang first. It may have been answered already.
            if let ringing = call, ringing.id == signal.id, ringing.chat.id == chat.id, ringing.pushed, ringing.offer == nil {
                call?.offer = offer
                if ringing.phase == .connecting { await accept(signal.id) }
                return
            }
            guard call?.id != signal.id, timestamp.timeIntervalSinceNow > -45,
                  seen[signal.id] == nil, finished[signal.id] == nil else { return }
            seen[signal.id] = Date()
            guard call == nil, limit.allows(signal.id, in: chat.id) else {
                missed(signal.id, room: chat.id, name: chat.title, at: timestamp, busy: call != nil)
                return
            }
            notice = nil
            call = Call(id: signal.id, chat: chat, offer: offer, phase: .incoming)
            hold(service)
            askForRelay(signal.id, service: service)
            if usesCallKit { ringer.report(signal.id, from: chat) } else { AudioServicesPlayAlertSound(kSystemSoundID_Vibrate) }
            expire(signal.id, after: .seconds(min(45, max(1, 45 + timestamp.timeIntervalSinceNow))))
        case .answer:
            guard call?.id == signal.id, call?.chat.id == chat.id, call?.phase == .dialing,
                  let peer, let answer = signal.sdp, validAudio(answer) else { return }
            call?.phase = .connecting
            expire(signal.id, after: .seconds(30))
            do {
                try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
                try requireCurrent(signal.id)
                remoteDescriptionSetFor = signal.id
                await drainRemoteCandidates(for: signal.id, on: peer)
                try requireCurrent(signal.id)
                monitorPeer(signal.id)
            } catch { failed(signal.id) }
        case .end, .decline:
            seen[signal.id] = Date()
            // Over before its push came, if one still does.
            guard call?.id == signal.id, call?.chat.id == chat.id else {
                finished[signal.id] = Date()
                return
            }
            notice = signal.kind == .decline ? "Call declined." : "Call ended."
            end(signal.id, .remoteEnded)
        case .candidates:
            guard call?.chat.id == chat.id, let list = signal.candidates, !list.isEmpty else { return }
            await receiveCandidates(VoiceCandidatesPacket(callId: signal.id, candidates: list))
        }
    }

    private func eligibleRoom(_ chat: ChatSummary, service: MatrixMessagesService) async throws -> Room {
        guard self.service === service, chat.canLinkCalendarCall, let person = chat.otherPerson,
              let room = try service.client.getRoom(roomId: chat.id), room.membership() == .joined else { throw CallFailure.unavailable }
        let info = try await room.roomInfo()
        guard info.isDirect, await room.isEncrypted() else { throw CallFailure.unavailable }
        let blocked = try await service.blocked()
        guard !blocked.contains(person) else { throw CallFailure.unavailable }
        let members = try await room.members()
        var joined: Set<String> = []
        while let chunk = members.nextChunk(chunkSize: 100) {
            guard !chunk.contains(where: { $0.membership == .invite }) else { throw CallFailure.unavailable }
            joined.formUnion(chunk.filter { $0.membership == .join }.map(\.userId))
        }
        guard joined == Set([person, service.userID]), self.service === service else { throw CallFailure.unavailable }
        return room
    }

    private func send(_ signal: VoiceSignal, to room: Room, whileCurrent: @MainActor () async -> Bool = { true }) async throws {
        guard await room.isEncrypted(), await whileCurrent() else { throw CallFailure.unavailable }
        if signal.kind == .invite || signal.kind == .answer || signal.kind == .candidates { try requireCurrent(signal.id) }
        let payload = String(decoding: try JSONEncoder().encode(signal), as: UTF8.self)
        let json = try QuietNote.content(type: VoiceSignal.messageType, payload: payload, words: signal.kind.words)
        _ = try await room.sendRaw(eventType: "m.room.message", content: json)
    }

    private func makePeer(_ id: UUID, service: MatrixMessagesService) async throws -> RTCPeerConnection {
        guard await AVAudioApplication.requestRecordPermission() else {
            if call?.id == id { notice = Self.needsMicrophone }
            throw CallFailure.unavailable
        }
        try requireCurrent(id)
        setupStarted = .now
        let servers = await relayServers(id, service: service)
        try requireCurrent(id)
        let audio = AVAudioSession.sharedInstance()
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceServers = servers
        let delegate = CallPeerDelegate { [weak self] candidate in
            Task { @MainActor in
                self?.didGatherCandidate(candidate, for: id)
            }
        }
        peerDelegate = delegate
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: delegate) else {
            throw CallFailure.unavailable
        }
        self.peer = peer
        try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        // With CallKit, iOS turns the audio on when it's this call's turn (CallRinger).
        if !usesCallKit { try audio.setActive(true) }
        let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "voice")
        guard peer.add(track, streamIds: ["voice"]) != nil else { throw CallFailure.unavailable }
        microphone = track
        applyAudio()
        return peer
    }

    private func didGatherCandidate(_ candidate: VoiceCandidate, for id: UUID) {
        guard call?.id == id else { return }
        pendingLocalCandidates.append(candidate)
        if localDescriptionReady, let room = activeRoom {
            Task { await flushLocalCandidates(for: id, to: room) }
        }
    }

    /// Sends gathered late ICE candidates via Matrix's own `m.call.candidates` event AND the
    /// encrypted `QuietNote` channel so `VoiceTimelineListener` delivers authenticated trickle routes live.
    /// Phones on older versions ignore unknown candidate packets and connect using the initial SDP.
    private func flushLocalCandidates(for id: UUID, to room: Room) async {
        guard call?.id == id, flushingCall == nil else { return }
        flushingCall = id
        defer { if flushingCall == id { flushingCall = nil } }
        while call?.id == id, !pendingLocalCandidates.isEmpty {
            let packets = VoiceCandidatesPacket.batches(callID: id, routes: pendingLocalCandidates)
            pendingLocalCandidates.removeAll()
            for packet in packets {
                guard call?.id == id else { return }
                try? await send(.init(id: id, kind: .candidates, sdp: nil, candidates: packet.candidates), to: room)
                guard call?.id == id, await room.isEncrypted(), call?.id == id else { return }
                if let json = try? packet.encodedJSON() {
                    _ = try? await room.sendRaw(eventType: VoiceCandidatesPacket.matrixEventType, content: json)
                }
            }
        }
    }

    /// Buffers or applies incoming remote `m.call.candidates` routes.
    func receiveCandidates(_ packet: VoiceCandidatesPacket) async {
        guard let id = packet.callUUID, call?.id == id else { return }
        pendingRemoteCandidates[id, default: []].append(contentsOf: packet.candidates)
        if remoteDescriptionSetFor == id, let peer {
            await drainRemoteCandidates(for: id, on: peer)
        }
    }

    private func drainRemoteCandidates(for id: UUID, on peer: RTCPeerConnection) async {
        guard let list = pendingRemoteCandidates.removeValue(forKey: id), !list.isEmpty else { return }
        for item in list {
            guard call?.id == id, self.peer === peer else { return }
            let candidate = RTCIceCandidate(sdp: item.candidate, sdpMLineIndex: item.sdpMLineIndex, sdpMid: item.sdpMid)
            try? await peer.add(candidate)
        }
    }

    /// The relay this call may need. Asked for as soon as there's a call, not once it's answered, so the server has
    /// the whole of the ringing to reply in and nobody waits for it.
    private func askForRelay(_ id: UUID, service: MatrixMessagesService) {
        guard relay?.call != id else { return }
        relay?.answer.cancel()
        relay = (id, Task { await self.findRelay(service) })
    }

    /// What has come back so far, or nothing after 1.2 seconds: a call doesn't wait for a slow relay to ring (CALL-01).
    private func relayServers(_ id: UUID, service: MatrixMessagesService) async -> [RTCIceServer] {
        askForRelay(id, service: service)
        guard let answer = relay?.answer else { return [] }
        let (stream, sink) = AsyncStream<[RelayConfig]>.makeStream()
        let timeout = Task {
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            sink.finish()
        }
        Task {
            sink.yield(await answer.value)
            sink.finish()
        }
        defer { timeout.cancel(); sink.finish() }
        for await found in stream {
            return found.map { config in
                if let username = config.username, let credential = config.credential {
                    return RTCIceServer(urlStrings: config.urls, username: username, credential: credential)
                }
                return RTCIceServer(urlStrings: config.urls)
            }
        }
        return []
    }

    private struct RelayConfig: Sendable {
        let urls: [String]
        let username: String?
        let credential: String?
    }

    /// Our own relay and the one the message server may name, both at once. The first with an address wins.
    private func findRelay(_ service: MatrixMessagesService) async -> [RelayConfig] {
        let edgeEndpoint = turnEndpoint
        let edgeTokenProvider = turnAuthToken
        let matrixEndpoint = URL(string: MatrixMessagesService.homeserver + "/_matrix/client/v3/voip/turnServer")
        let matrixToken = (try? service.client.session())?.accessToken
        return await withTaskGroup(of: [RelayConfig].self) { group in
            if let endpoint = edgeEndpoint, let provider = edgeTokenProvider {
                group.addTask {
                    guard let token = await provider(), !Task.isCancelled else { return [] }
                    struct EdgeRelay: Decodable {
                        struct Entry: Decodable {
                            let urls: [String]
                            let username: String?
                            let credential: String?
                        }
                        let iceServers: [Entry]
                    }
                    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    request.httpMethod = "POST"
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let parsed = try? JSONDecoder().decode(EdgeRelay.self, from: data) else { return [] }
                    return parsed.iceServers.compactMap { entry -> RelayConfig? in
                        let urls = entry.urls.filter { $0.hasPrefix("turn:") || $0.hasPrefix("turns:") || $0.hasPrefix("stun:") }
                        guard !urls.isEmpty else { return nil }
                        return RelayConfig(urls: urls, username: entry.username, credential: entry.credential)
                    }
                }
            }
            if let endpoint = matrixEndpoint, let token = matrixToken {
                group.addTask {
                    struct Relay: Decodable {
                        let uris: [String]
                        let username: String
                        let password: String
                    }
                    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let relay = try? JSONDecoder().decode(Relay.self, from: data) else { return [] }
                    let urls = relay.uris.filter { $0.hasPrefix("turn:") || $0.hasPrefix("turns:") || $0.hasPrefix("stun:") }
                    guard !urls.isEmpty else { return [] }
                    return [RelayConfig(urls: urls, username: relay.username, credential: relay.password)]
                }
            }
            for await candidate in group where !candidate.isEmpty {
                group.cancelAll()
                return candidate
            }
            return []
        }
    }

    /// Sends the SDP once ICE completes OR after 2 seconds (`IceGatherPolicy.initialWait`),
    /// whichever comes first, then trickles later routes via `m.call.candidates`.
    private func localDescription(_ peer: RTCPeerConnection, offer: Bool, id: UUID) async throws -> String {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let description: RTCSessionDescription
        if offer {
            description = try await peer.offer(for: constraints)
        } else {
            description = try await peer.answer(for: constraints)
        }
        try requireCurrent(id)
        try await peer.setLocalDescription(description)
        let start = setupStarted
        while true {
            try requireCurrent(id)
            let elapsed = start.duration(to: .now)
            let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let sdp = peer.localDescription?.sdp
            if let sdp, validAudio(sdp),
               IceGatherPolicy.shouldSendSDP(isComplete: peer.iceGatheringState == .complete, hasSDP: true, elapsed: elapsedSeconds) {
                return sdp
            }
            guard let delay = IceGatherPolicy.nextPoll(after: elapsed) else { break }
            try await Task.sleep(for: delay)
        }
        throw CallFailure.unavailable
    }

    private func validAudio(_ sdp: String) -> Bool {
        let lines = sdp.split(whereSeparator: \.isNewline)
        let media = lines.filter { $0.hasPrefix("m=") }
        return sdp.utf8.count <= 20_000 && media.count == 1 && media[0].hasPrefix("m=audio ")
            && lines.contains { $0.hasPrefix("a=fingerprint:sha-256 ") }
    }

    private func requireCurrent(_ id: UUID) throws {
        guard !Task.isCancelled, call?.id == id else { throw CancellationError() }
    }

    private func monitorPeer(_ id: UUID) {
        guard call?.id == id else { return }
        monitor?.cancel()
        monitor = Task { [weak self] in
            var disconnectedSince: ContinuousClock.Instant?
            while !Task.isCancelled, let self, self.call?.id == id, let peer = self.peer {
                switch peer.connectionState {
                case .connected:
                    disconnectedSince = nil
                    self.call?.phase = .connected
                    if self.call?.connectedAt == nil {
                        self.call?.connectedAt = Date()
                        if self.usesCallKit { self.ringer.connected(id) }
                    }
                    self.timeout?.cancel()
                case .failed, .closed:
                    self.failed(id)
                    return
                case .disconnected:
                    let now = ContinuousClock.now
                    if let disconnectedSince, disconnectedSince.duration(to: now) > .seconds(12) {
                        self.failed(id)
                        return
                    }
                    if disconnectedSince == nil { disconnectedSince = now }
                default: break
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    private func expire(_ id: UUID, after duration: Duration) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, self.call?.id == id else { return }
            if self.call?.phase == .incoming {
                self.notice = "Missed call."
                self.end(id, .unanswered)
            } else {
                self.notice = self.call?.phase == .dialing ? "No answer." : "The call didn't connect."
                Task { await self.hangUp(id) }
            }
        }
    }

    private func failed(_ id: UUID) {
        guard let call, call.id == id else { return }
        if call.connectedAt != nil { self.call?.dropped = true }
        if notice == nil { notice = call.connectedAt == nil ? "Couldn't connect the voice call." : "The call dropped." }
        Task { await hangUp(id) }
    }

    /// Ends one call here, and tells iOS why.
    private func end(_ id: UUID, _ why: CXCallEndedReason, log: Bool = true) {
        guard call?.id == id else { return }
        reset(why, log: log)
    }

    /// Ends the call here. `log` is false when it was answered or declined on another of this person's devices.
    private func reset(_ why: CXCallEndedReason = .failed, log: Bool = true) {
        timeout?.cancel()
        monitor?.cancel()
        if let call {
            finished[call.id] = Date()
            // Closed or locked, nobody is looking, and an old notice would be waiting when Totality next opens.
            if UIApplication.shared.applicationState == .background { notice = nil }
            ringer.ended(call.id, why)
            if log, !call.outgoing || call.invited { self.log(Self.record(call, declined: declining)) }
            else { Task { await MessagesNotifications.clearCallAlerts(room: call.chat.id) } }
        }
        declining = false
        held = false
        isOnHold = false
        localDescriptionReady = false
        pendingLocalCandidates.removeAll()
        flushingCall = nil
        relay?.answer.cancel()
        relay = nil
        pendingRemoteCandidates.removeAll()
        remoteDescriptionSetFor = nil
        activeRoom = nil
        peerDelegate = nil
        call = nil
        if let holding {
            self.holding = nil
            release(holding)
        }
        let usedAudio = peer != nil
        peer?.close()
        peer = nil
        microphone = nil
        muted = false
        speaker = false
        if usedAudio, !usesCallKit { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    // MARK: Afterwards

    /// Keeps the chat in sync for as long as the call lasts.
    private func hold(_ service: MatrixMessagesService) {
        guard holding !== service else { return }
        if let holding { release(holding) }
        holding = service
        service.holdForCall()
        Task { await service.syncForCall() }
    }

    /// Back in the background with no call left, the sync stops before iOS suspends the app.
    private func release(_ service: MatrixMessagesService) {
        let time = BackgroundTime("Pause message sync")
        Task {
            service.releaseAfterCall()
            if UIApplication.shared.applicationState == .background, !AppRefresh.shared.isWorkingInBackground { await service.pauseSync() }
            time.end()
        }
    }

    private func log(_ record: CallRecord) {
        let account = service?.account ?? SharedContainer.account
        if let account {
            // It waits there until the history has kept it. Without a Keychain to wait in, it goes straight over.
            if WaitingCalls.add(record, account: account) { handOverWaiting() }
            else if let history, history.account == account { Task { _ = await history.save(record) } }
        }
        Task {
            await MessagesNotifications.clearCallAlerts(room: record.room)
            guard record.isMissed, UIApplication.shared.applicationState != .active else { return }
            let note = MessagesPushWords.missedCall(from: record.name, room: record.room, call: record.id, date: record.startedAt)
            guard let alert = PlannedAlert.plan(note, preferences: NotificationSettingsStore.shared.current, now: Date(), owner: account) else { return }
            await SystemAlertPoster.shared.post(alert)
        }
    }

    /// People's history has opened, or with nil has closed. Calls that ended meanwhile are handed over.
    func keepCalls(for account: String?, save: (@MainActor (CallRecord) async -> Bool)?) {
        history = if let account, let save { (account, save) } else { nil }
        handOverWaiting()
    }

    private func handOverWaiting() {
        guard let history else { return }
        // Read now, since signing out clears the list.
        let calls = WaitingCalls.all(account: history.account)
        guard !calls.isEmpty else { return }
        Task {
            for call in calls {
                if await history.save(call) { WaitingCalls.kept(call.id, account: history.account) }
            }
        }
    }

    private enum CallFailure: Error { case unavailable }
    private static let needsMicrophone = "Allow the microphone in Settings to make calls."

    /// What People's call history keeps of a call that just ended: nothing of the call's audio or signals.
    static func record(_ call: Call, declined: Bool, now: Date = Date()) -> CallRecord {
        let direction: CallRecord.Direction = switch (call.outgoing, call.connectedAt != nil) {
        case (true, true): .outgoing
        case (true, false): .unanswered
        case (false, true): .incoming
        case (false, false): declined ? .declined : .missed
        }
        return CallRecord(
            id: call.id, room: call.chat.id, name: call.chat.title, direction: direction,
            startedAt: call.startedAt, duration: call.connectedAt.map { now.timeIntervalSince($0) },
            dropped: call.dropped ? true : nil
        )
    }
}

private struct VoiceTimelineEvent: Sendable {
    let signal: VoiceSignal
    let timestamp: Date
    let isOwn: Bool
}

private final class VoiceTimelineListener: TimelineListener {
    let sender: String?
    let own: String
    let update: @Sendable ([VoiceTimelineEvent]) -> Void
    init(sender: String?, own: String, _ update: @escaping @Sendable ([VoiceTimelineEvent]) -> Void) {
        self.sender = sender
        self.own = own
        self.update = update
    }

    private static func authenticated(_ shield: ShieldState) -> Bool {
        switch shield {
        // A contact's Matrix identity may be personally unverified. The device
        // still has to be signed by that identity for the call signal to count.
        case .none, .red(.unverifiedIdentity), .grey(.unverifiedIdentity):
            return true
        case .red, .grey:
            return false
        }
    }

    func onUpdate(diff: [TimelineDiff]) {
        let events: [VoiceTimelineEvent] = diff.flatMap { change -> [TimelineItem] in
            switch MatrixChat.change(change) {
            case .append(let items), .reset(let items): items
            case .pushFront(let item), .pushBack(let item), .insert(_, let item), .set(_, let item): [item]
            default: []
            }
        }.compactMap { item in
            guard let event = item.asEvent(), event.isRemote, event.sender == sender || event.sender == own,
                  event.forwarder == nil,
                  case .msgLike(let like) = event.content,
                  case .message(let message) = like.kind,
                  let note = message.msgType.quietNote,
                  let signal = VoiceSignal(type: note.type, payload: note.payload),
                  Self.authenticated(event.lazyProvider.getShields(strict: true)) else { return nil }
            return VoiceTimelineEvent(signal: signal, timestamp: MatrixMessagesService.date(event.timestamp), isOwn: event.sender == own)
        }
        if !events.isEmpty { update(events) }
    }
}

private final class CallPeerDelegate: NSObject, RTCPeerConnectionDelegate {
    private let onCandidate: @Sendable (VoiceCandidate) -> Void

    init(onCandidate: @escaping @Sendable (VoiceCandidate) -> Void) {
        self.onCandidate = onCandidate
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        onCandidate(VoiceCandidate(candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex))
    }
}

struct VoiceCallsHome: View {
    let calls: VoiceCalls
    let people: MessagesPeople
    let chats: [ChatSummary]
    let history: [CallRecord]
    let historyDate: Date
    let ready: Bool
    let close: () -> Void
    @Bindable private var callSettings = CallSettings.shared
    @State private var pickingCall = false

    private var isSample: Bool {
        #if DEBUG
        DebugSampleAssets.isSample
        #else
        false
        #endif
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Calls", onBack: close) {
                HeaderButton("New call", systemImage: "plus") { pickingCall = true }
                    .disabled(isSample || !ready || chats.isEmpty)
            }
            .padding(.horizontal, Space.s4)
            .headerTop()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.s4) {
                        if let notice = calls.notice {
                            Label(notice, systemImage: "info.circle")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        if !ready && !history.isEmpty && !isSample {
                            HStack(spacing: Space.s2) {
                                Image(systemName: "wifi.slash").accessibilityHidden(true)
                                Text("Messages isn't connected — connect to call back.")
                            }
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        }
                        if !history.isEmpty {
                            historyCard
                        } else if !ready {
                            EmptyCard("Messages isn't connected", systemImage: "phone")
                        } else if chats.isEmpty {
                            EmptyCard("No calls yet", systemImage: "phone")
                        } else {
                            chatsCard
                        }

                        // Settings card matching calls-light.jpg (CALL-02, CALL-03)
                        if callSettings.isAvailable {
                            settingsCard.disabled(isSample)
                        }
                    }
                    .padding(Space.s4)
                }
                .onChange(of: calls.highlightedCallID, initial: true) { _, target in
                    guard let target else { return }
                    withMotion(Motion.smooth) { proxy.scrollTo(target, anchor: .center) }
                }
            }
            .topScrollFade()
        }
        // The page's one backdrop, as on every other module; without it the screen was flat white.
        .background(Backdrop())
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheet(isPresented: $pickingCall) {
            NavigationStack {
                ScrollView {
                    LazyVStack(spacing: Space.s2) {
                        ForEach(chats) { chat in
                            Button {
                                pickingCall = false
                                Task { await calls.dial(chat) }
                            } label: {
                                HStack(spacing: Space.s3) {
                                    PersonFace(photo: chat.otherPerson.flatMap { people.profile(ofMatrixID: $0)?.photo }, name: chat.title, diameter: Space.s7)
                                    Text(chat.title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                    Spacer(minLength: 0)
                                    Image(systemName: "phone").foregroundStyle(theme.accent.color).accessibilityHidden(true)
                                }
                                .padding(Space.s3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .itemCard()
                            }
                            .buttonStyle(SoftPress())
                        }
                    }
                    .padding(Space.s4)
                }
                .background(Backdrop())
                .sheetHeader("New call", close: "Cancel", onClose: { pickingCall = false })
            }
        }
    }

    private var historyCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(history.enumerated()), id: \.element.id) { index, record in
                historyRow(record)
                if index < history.count - 1 {
                    Divider().padding(.leading, Space.s4 + Space.s7 + Space.s3)
                }
            }
        }
        .padding(.vertical, Space.s2)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func historyRow(_ record: CallRecord) -> some View {
        let theme = Theme.current
        let matchingChat = chats.first(where: { $0.id == record.room })
        let photo = matchingChat?.otherPerson.flatMap { people.profile(ofMatrixID: $0)?.photo }
        let isHighlighted = calls.highlightedCallID == record.id
        return HStack(spacing: Space.s3) {
            PersonFace(photo: photo, name: record.name, diameter: Space.s7)
            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                Text(record.name)
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(record.isMissed ? theme.danger.color : theme.textPrimary.color)
                    .lineLimit(1)
                Text(record.historyDetail(now: historyDate, calendar: .current))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HeaderPill("Call \(record.name)", systemImage: "phone", iconOnly: true) {
                if let matchingChat {
                    Task { await calls.dial(matchingChat) }
                }
            }
            .disabled(isSample || !ready || calls.call != nil || matchingChat == nil)
        }
        .padding(.vertical, Space.s2)
        .padding(.horizontal, Space.s4)
        .selectionWash(isHighlighted, in: RoundedRectangle(cornerRadius: Radius.sm))
        .id(record.id)
    }

    private var chatsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
                chatRow(chat)
                if index < chats.count - 1 {
                    Divider().padding(.leading, Space.s4 + Space.s7 + Space.s3)
                }
            }
        }
        .padding(.vertical, Space.s2)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func chatRow(_ chat: ChatSummary) -> some View {
        let photo = chat.otherPerson.flatMap { people.profile(ofMatrixID: $0)?.photo }
        return HStack(spacing: Space.s3) {
            PersonFace(photo: photo, name: chat.title, diameter: Space.s7)
            Text(chat.title).font(Typeface.tileRow.weight(.semibold)).lineLimit(2)
            Spacer(minLength: 0)
            HeaderPill("Call \(chat.title)", systemImage: "phone", iconOnly: true) {
                Task { await calls.dial(chat) }
            }
            .disabled(calls.call != nil)
        }
        .padding(.vertical, Space.s2)
        .padding(.horizontal, Space.s4)
    }

    private var settingsCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Toggle("Ring like a phone call", isOn: $callSettings.ringsLikePhone)
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .onChange(of: callSettings.ringsLikePhone) { _, _ in Haptics.play(.toggle) }
            Divider()
            VStack(alignment: .leading, spacing: Space.s1) {
                Toggle("Show in the Phone app's Recents", isOn: $callSettings.showsInRecents)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .onChange(of: callSettings.showsInRecents) { _, _ in Haptics.play(.toggle) }
                Text("Your Totality call history syncs sealed between your devices. Turning this on also shares calls with the Phone app and iCloud.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

struct VoiceCallPresentation: ViewModifier {
    let calls: VoiceCalls
    let people: MessagesPeople
    let showingCalls: Bool
    /// Only the topmost screen shows the call. Behind an open module it would never appear, and its alert would
    /// close the module.
    let isTop: Bool

    func body(content: Content) -> some View {
        content
            // While iOS is ringing, its own banner is the way to answer.
            .sheet(isPresented: Binding(get: { isTop && calls.call != nil && !(calls.usesCallKit && calls.call?.phase == .incoming) }, set: { _ in })) {
                VoiceCallSheet(calls: calls, people: people)
                    .presentationBackground(Theme.current.bg.color)
            }
            .alert("Voice call", isPresented: Binding(
                get: { isTop && !showingCalls && calls.call == nil && calls.notice != nil },
                set: { if !$0 { calls.notice = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(calls.notice ?? "")
            }
    }
}

private struct VoiceCallSheet: View {
    let calls: VoiceCalls
    let people: MessagesPeople

    var body: some View {
        if let call = calls.call {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.21, green: 0.23, blue: 0.27), Color(red: 0.09, green: 0.09, blue: 0.11)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
                VStack(spacing: Space.s5) {
                    Spacer(minLength: Space.s6)
                    PersonFace(photo: call.chat.otherPerson.flatMap { people.profile(ofMatrixID: $0)?.photo }, name: call.chat.title, diameter: Space.s8 * 2.2)
                        .accessibilityHidden(true)
                    VStack(spacing: Space.s2) {
                        Text(call.chat.title)
                            .font(Typeface.display)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        if let connectedAt = call.connectedAt, call.phase == .connected {
                            TimelineView(.periodic(from: connectedAt, by: 1)) { ctx in
                                let seconds = max(0, Int(ctx.date.timeIntervalSince(connectedAt)))
                                Text(String(format: "Connected · %d:%02d", seconds / 60, seconds % 60))
                                    .font(Typeface.callout.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        } else {
                            Text(call.phase.rawValue)
                                .font(Typeface.callout)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    if let notice = calls.notice {
                        Text(notice).font(Typeface.callout).foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    VStack(spacing: Space.s4) {
                        if call.phase == .connected {
                            HStack(spacing: Space.s5) {
                                callControl(calls.muted ? "Unmute" : "Mute", symbol: calls.muted ? "mic.slash" : "mic",
                                            selected: calls.muted) { calls.toggleMute() }
                                callControl("Speaker", symbol: calls.speaker ? "speaker.wave.2.fill" : "speaker.wave.2",
                                            selected: calls.speaker) { calls.toggleSpeaker() }
                                callControl(calls.isOnHold ? "Resume" : "Hold", symbol: calls.isOnHold ? "play.fill" : "pause.fill",
                                            selected: calls.isOnHold) { calls.toggleHold() }
                            }
                        }
                        HStack(spacing: Space.s6) {
                            if call.phase == .incoming {
                                callControl("Answer", symbol: "phone.fill", positive: true) { Task { await calls.answer() } }
                            }
                            callControl(call.phase == .incoming ? "Decline" : "End", symbol: "phone.down.fill", destructive: true) {
                                Task { await calls.hangUp() }
                            }
                        }
                    }
                    .padding(.bottom, Space.s6)
                }
                .padding(.horizontal, Space.s6)
            }
            .interactiveDismissDisabled()
        }
    }

    private func callControl(_ title: String, symbol: String, selected: Bool = false,
                             destructive: Bool = false, positive: Bool = false, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        let fill: Color = destructive ? theme.danger.color : positive ? Color.green : (selected ? .white : .white.opacity(0.18))
        let fg: Color = selected ? .black : .white
        return Button(role: destructive ? .destructive : nil, action: action) {
            VStack(spacing: Space.s2) {
                Image(systemName: symbol)
                    .font(Typeface.title)
                    .foregroundStyle(fg)
                    .fixedIcon()
                    .frame(width: Space.s8 + Space.s2, height: Space.s8 + Space.s2)
                    .background(fill, in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(Typeface.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize()
            }
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
