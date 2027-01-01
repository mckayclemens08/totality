import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

/// Stage 8: kept areas, the walk's draft, the front's filters and what the recording screen says.
@MainActor
@Suite struct HikingStage8Tests {
    private func make(_ http: FakeHTTP, _ location: FakeLocation, _ log: HikeLog) -> HikingModel {
        HikingModel(log: log, trails: OverpassTrails(http: http), elevation: OpenMeteoElevation(http: http),
                    location: location, units: HikeUnits(metric: true))
    }

    private func newLog() throws -> HikeLog { HikeLog(store: MemoryBlobStore(), rootKey: try .generate()) }

    @Test("Going to another area and back asks the server nothing, even on a pull")
    func areasAreKept() async throws {
        let http = FakeHTTP()
        http.answer("overpass-api.de", with: overpassAnswer)
        let location = FakeLocation()
        let model = make(http, location, try newLog())
        await model.load()
        let a = location.spot
        await model.loadNearby()
        location.spot = GeoPoint(latitude: 40.60, longitude: -111.70)
        await model.pull()
        #expect(http.requests.count == 2)
        location.spot = a
        await model.pull()
        #expect(http.requests.count == 2)
        #expect(model.nearbyState == .ready)
        // A pull for the area on screen does ask again.
        await model.pull()
        #expect(http.requests.count == 3)
    }

    @Test("After a restart an area asked before asks nothing, offline too, empty lists included, one account at a time")
    func areasOutliveARestart() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let http = FakeHTTP()
        http.answer("overpass-api.de", with: #"{"elements":[]}"#)
        let location = FakeLocation()
        let a = location.spot
        let b = GeoPoint(latitude: 40.60, longitude: -111.70)
        let first = make(http, location, HikeLog(store: store, rootKey: key))
        await first.load()
        // Asked twice at once: one lookup.
        async let one: Void = first.loadNearby()
        async let two: Void = first.loadNearby()
        _ = await (one, two)
        location.spot = b
        await first.loadNearby()
        #expect(http.requests.count == 2)

        http.failure = .offline
        let restarted = make(http, location, HikeLog(store: store, rootKey: key))
        await restarted.load()
        location.spot = a
        await restarted.loadNearby()
        #expect(http.requests.count == 2 && restarted.nearbyState == .ready && restarted.nearby.isEmpty)

        let other = make(http, location, HikeLog(store: store, rootKey: try .generate()))
        await other.load()
        #expect(other.nearbyState != .ready, "another account sees none of these areas")
        await other.loadNearby()
        #expect(http.requests.count > 2 && other.nearbyState == .offline)
    }

    @Test("A finished or discarded walk leaves no draft to carry on with")
    func noDraftComesBack() async throws {
        let log = try newLog()
        let location = FakeLocation()
        let model = make(FakeHTTP(), location, log)
        await model.load()
        for finishes in [true, false] {
            model.startRecording()
            for (index, point) in walk(points: 12).enumerated() {
                location.send(point, at: Date(timeIntervalSince1970: 1_000 + Double(index) * 10))
            }
            if finishes {
                #expect(await model.finish() != nil)
            } else {
                model.discard()
                await model.flushDraftSave()
            }
            while await log.loadDraft() != nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(await log.loadDraft() == nil)
        }
    }

    @Test("A killed app gets the walk back to within a few points")
    func restoresAfterTermination() async throws {
        let log = try newLog()
        let location = FakeLocation()
        let first = make(FakeHTTP(), location, log)
        await first.load()
        first.startRecording()
        let points = walk(points: 23)
        for (index, point) in points.enumerated() {
            location.send(point, at: Date(timeIntervalSince1970: 1_000 + Double(index) * 5))
        }
        // No finish: only what was sealed on the way is there.
        while (await log.loadDraft()?.segments.flatMap { $0 }.count ?? 0) < points.count - HikingModel.draftSavePoints {
            try await Task.sleep(for: .milliseconds(10))
        }
        let next = make(FakeHTTP(), FakeLocation(), log)
        await next.load()
        #expect(next.recoverableRecording != nil)
        next.startRecording()
        #expect(next.recording == nil)
    }

    @Test("Short and offline filters")
    func filters() {
        let short = Trail(id: "way/1", name: "Short", lines: [walk(points: 5)])
        let long = Trail(id: "way/2", name: "Long", lines: [walk(points: 3, step: 6_000)])
        var filter = NearbyTrailFilter()
        filter.shortOnly = true
        #expect(filter.matches([short, long], saved: []).map(\.id) == ["way/1"])
        filter = NearbyTrailFilter()
        filter.offlineOnly = true
        #expect(filter.matches([short, long], saved: [long]).map(\.id) == ["way/2"])
    }

    @Test("The recording screen says when GPS is lost")
    func signalLost() {
        var track = TrackBuilder()
        let now = Date(timeIntervalSince1970: 5_000)
        #expect(RecordingView.warning(track, locationOff: false, now: now) == "Waiting for your location…")
        _ = track.add(walk(points: 1)[0], accuracy: 5, at: now)
        #expect(RecordingView.warning(track, locationOff: false, now: now.addingTimeInterval(10)) == nil)
        #expect(RecordingView.warning(track, locationOff: false, now: now.addingTimeInterval(31))?.hasPrefix("GPS signal lost") == true)
        track.pause()
        #expect(RecordingView.warning(track, locationOff: false, now: now.addingTimeInterval(600)) == nil)
    }

    @Test("The board sentence names everything that's sent")
    func boardDisclosure() {
        for field in ["time", "distance", "height gain", "trail", "season", "day"] {
            #expect(HikingModel.boardSends.contains(field))
        }
    }

    @Test("A trail's walking time is there and back, or once round a loop")
    func estimate() {
        let line = walk(points: 451)
        let out = Trail(id: "way/1", name: "Out", lines: [line]).walkingEstimate
        #expect(!out.isLoop)
        #expect(abs(out.seconds - 7_200) < 60)
        let loop = Trail(id: "way/2", name: "Loop", lines: [line + line.reversed()]).walkingEstimate
        #expect(loop.isLoop)
    }
}
