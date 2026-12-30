import Foundation
import Testing
@testable import TotalityUI

struct CallPresentationTests {
    /// Ruled (stage 4, decision 20): it's privacy text, so it shows under the switch, though the mockup has none.
    @Test func recentsSharingIsSaidUnderTheSwitch() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("App/Totality/VoiceCalls.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "SwitchRow(\"Show in the Phone app’s Recents\""))
        let row = try #require(source[start.upperBound...].components(separatedBy: ".onChange").first)
        #expect(row.contains("detail:"))
        #expect(row.contains("shares calls with the Phone app and iCloud"))
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let name = "Dana Whitfield"

    @Test func connectedTimeAndHoldAvailability() {
        let waiting = CallPresentation(name: name, stage: .waiting("Connecting…"))
        #expect(waiting.actions == [.end])
        #expect(waiting.status(at: now) == "Connecting…")
        let active = CallPresentation(name: name, stage: .active(now))
        #expect(active.actions == [.mute, .speaker, .end])
        #expect(active.status(at: now.addingTimeInterval(-1)) == "Connected · 0:00")
        #expect(active.status(at: now.addingTimeInterval(65)) == "Connected · 1:05")
        let held = CallPresentation(name: name, stage: .active(now), held: true)
        #expect(held.actions.contains(.hold))
        #expect(held.status(at: now) == "On hold · 0:00")
    }

    @Test func newCallAndCallbackNeverDialFromSamplesOrUnavailableRooms() {
        for ready in [true, false] {
            for busy in [true, false] {
                #expect(CallsListState.destination(hasChat: true, sample: true, ready: ready, busy: busy) == .preview)
                #expect(CallsListState.destination(hasChat: false, sample: false, ready: ready, busy: busy) == .unavailable)
                let destination = CallsListState.destination(hasChat: true, sample: false, ready: ready, busy: busy)
                #expect(destination == (ready && !busy ? .dial : .unavailable))
            }
        }
    }

    @Test func disconnectedHistoryAndFirstUse() {
        #expect(CallsListState.resolve(history: true, ready: false, people: false) == .history)
        #expect(CallsListState.resolve(history: true, ready: true, people: true) == .history)
        #expect(CallsListState.resolve(history: false, ready: false, people: true) == .disconnected)
        #expect(CallsListState.resolve(history: false, ready: true, people: true) == .people)
        #expect(CallsListState.resolve(history: false, ready: true, people: false) == .empty)
    }

    #if DEBUG
    @Test func launchStatesHideLiveContent() {
        for (value, expected) in [("empty", CallsListState.empty), ("failed", .failed), ("loading", .loading)] {
            let fixture = CallsListState.fixture(value)
            #expect(CallsListState.resolve(history: true, ready: true, people: true, override: fixture) == expected)
        }
        #expect(CallsListState.resolve(history: true, ready: true, people: true, override: .failed, retried: true) == .empty)
        #expect(CallsListState.fixture("sample") == nil)
        #expect(CallsListState.fixture("offline") == nil)
    }

    @Test func ringingCanBeDeclinedOrAnsweredLocally() throws {
        #expect(CallPresentation.sample(page: nil, name: name, now: now) == nil)
        #expect(CallPresentation.sample(page: "chat", name: name, now: now) == nil)
        let ring = try #require(CallPresentation.sample(page: "ringing", name: name, now: now))
        #expect(ring.name == name)
        #expect(ring.status(at: now) == "Totality Audio")
        #expect(ring.actions == [.decline, .accept])
        #expect(ring.previewAfter(.mute, now: now) == ring)
        #expect(ring.previewAfter(.decline, now: now) == nil)
        let answered = try #require(ring.previewAfter(.accept, now: now))
        #expect(answered.stage == .active(now))
        #expect(answered.previewAfter(.end, now: now) == nil)
    }

    @Test func previewControlsAreIndependentAndReversible() throws {
        let call = try #require(CallPresentation.sample(page: "call", name: name, now: now))
        #expect(call.status(at: now) == "Connected · 0:48")
        #expect(call.status(at: now.addingTimeInterval(15)) == "Connected · 0:48")
        #expect(call.actions == [.mute, .speaker, .hold, .end])
        let muted = try #require(call.previewAfter(.mute, now: now))
        #expect(muted.muted && !muted.speaker && !muted.held)
        let speaker = try #require(muted.previewAfter(.speaker, now: now))
        #expect(speaker.speaker && speaker.muted)
        let held = try #require(speaker.previewAfter(.hold, now: now))
        #expect(held.held && held.muted && held.speaker)
        #expect(held.previewAfter(.hold, now: now) == speaker)
        #expect(speaker.previewAfter(.speaker, now: now) == muted)
        #expect(muted.previewAfter(.mute, now: now) == call)
        #expect(held.previewAfter(.end, now: now) == nil)
    }
    #endif
}

@MainActor
private final class CallButtonRecorder: CallControlTarget {
    var displayedCallID: UUID?
    var events: [String] = []
    func answer() async { events.append("answer") }
    func hangUp() async { events.append("hangUp") }
    func toggleMute() { events.append("mute") }
    func toggleSpeaker() { events.append("speaker") }
    func toggleHold() { events.append("hold") }
}

extension CallPresentationTests {
    @MainActor @Test func buttonsReachOnlyTheCurrentCallsControls() async {
        let target = CallButtonRecorder()
        let id = UUID()
        target.displayedCallID = id
        let ring = CallPresentation(name: name, stage: .ringing)
        await ring.perform(.decline, for: id, on: target)
        await ring.perform(.accept, for: id, on: target)
        let active = CallPresentation(name: name, stage: .active(now), canHold: true)
        for action in active.actions { await active.perform(action, for: id, on: target) }
        #expect(target.events == ["hangUp", "answer", "mute", "speaker", "hold", "hangUp"])
        target.events = []
        let unsupported = CallPresentation(name: name, stage: .active(now))
        await unsupported.perform(.hold, for: id, on: target)
        await ring.perform(.speaker, for: id, on: target)
        target.displayedCallID = UUID()
        await active.perform(.end, for: id, on: target)
        await ring.perform(.accept, for: id, on: target)
        #expect(target.events.isEmpty)
    }
}
