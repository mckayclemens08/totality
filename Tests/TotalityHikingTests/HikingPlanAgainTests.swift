import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

/// A store that refuses writes while `full` is set, as a full iPhone does.
private final class FillingStore: BlobStore, @unchecked Sendable {
    private let inner = MemoryBlobStore()
    private let lock = NSLock()
    private var isFull = false
    var full: Bool {
        get { lock.withLock { isFull } }
        set { lock.withLock { isFull = newValue } }
    }
    func read(_ name: String) throws -> Data? { try inner.read(name) }
    func write(_ data: Data, as name: String) throws {
        if full { throw CocoaError(.fileWriteOutOfSpace) }
        try inner.write(data, as: name)
    }
    func delete(_ name: String) throws { try inner.delete(name) }
    func names() throws -> [String] { try inner.names() }
}

@MainActor
@Suite("Hiking: a full iPhone, and planning a past hike again")
struct HikingPlanAgainTests {
    private func settle(_ model: HikingModel) async { await model.flushDraftSave() }

    @Test("Two saves failing in a row is said out loud, and stops being said once one works")
    func fullStorageIsSaid() async throws {
        let store = FillingStore()
        let location = FakeLocation()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let model = HikingModel(log: HikeLog(store: store, rootKey: try .generate()), location: location,
                                units: HikeUnits(metric: true), now: { start })
        model.startRecording()
        await settle(model)
        #expect(model.saveWarning == nil)
        store.full = true
        await settle(model)
        #expect(model.saveWarning == nil, "one failure is only tried again")
        location.send(GeoPoint(latitude: 40.63, longitude: -111.72), at: start)
        for _ in 0..<200 where model.saveWarning == nil { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.saveWarning == "Not being saved: storage is full.")
        store.full = false
        await settle(model)
        #expect(model.saveWarning == nil)
    }

    @Test("A copy takes the route, time, length and last packing list, and leaves the hike alone")
    func planAgain() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let started = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86400) + 7 * 3600)
        let hike = Hike(title: "Lake Blanche", startedAt: started, endedAt: started.addingTimeInterval(9000), seconds: 8000,
                        segments: [[GeoPoint(latitude: 40.6, longitude: -111.7), GeoPoint(latitude: 40.61, longitude: -111.7)]],
                        trailID: "way/1", updatedAt: started)
        let before = hike
        let earlier = TripTemplate(trailID: "way/1", packing: ["Water", "Map"])
        let copy = TripTemplate.again(hike, trailName: "Blanche Trail", earlier: [earlier], calendar: calendar)
        #expect(copy.id != earlier.id)
        #expect(copy.name == "Lake Blanche" && copy.trailID == "way/1" && copy.trailName == "Blanche Trail")
        #expect(copy.startHour == 7 && copy.startMinute == 0 && copy.hours == 2.5)
        #expect(copy.packing == ["Water", "Map"])
        #expect(hike == before)
    }

    @Test("A board season ends on the first day of the next quarter")
    func seasonEnds() {
        #expect(Season.ends(Date(timeIntervalSince1970: 1_798_700_000)).contains("1"))
    }
}
