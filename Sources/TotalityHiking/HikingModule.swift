import Foundation
import TotalityCore

/// Hiking's entry in the registry (issue 240, section 5). It meets other modules only here and through the
/// `PostDraft` it hands the app to share a hike. Search reads only what's sealed on this iPhone, and nothing
/// searched for is sent.
public struct HikingModule: ContentHandler, ModuleSearcher {
    public let module = ModuleID.hiking
    public let kinds: Set<ContentKind> = [.hike]
    private let log: HikeLog?
    private let units: @Sendable () -> HikeUnits
    private let loadedHikes: @Sendable () async -> [Hike]?

    public init(
        log: HikeLog?, units: @escaping @Sendable () -> HikeUnits = { HikeUnits(locale: .autoupdatingCurrent) },
        loadedHikes: @escaping @Sendable () async -> [Hike]? = { nil }
    ) {
        self.log = log
        self.units = units
        self.loadedHikes = loadedHikes
    }

    public func search(_ query: String) async throws -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard let log, !terms.isEmpty else { return [] }
        let units = units()
        var hits: [SearchHit] = []
        for hike in await log.hikes() where terms.allSatisfy({ SearchText.find($0, in: hike.title) != nil }) {
            let day = hike.startedAt.formatted(date: .abbreviated, time: .omitted)
            hits.append(SearchHit(module: .hiking, itemID: hike.id.uuidString, title: hike.title, detail: "\(units.distance(hike.metres)) · \(day)"))
        }
        try Task.checkCancellation()
        for trail in await log.savedTrails() where terms.allSatisfy({ SearchText.find($0, in: trail.name) != nil }) {
            hits.append(SearchHit(module: .hiking, itemID: trail.id, title: trail.name, detail: "Saved trail · \(units.distance(trail.metres))"))
        }
        return hits
    }
}

extension HikingModule: ContentProvider {
    public func attachable() async throws -> [ContentRef] {
        guard let log else { throw HikingError.closed }
        let visible = await loadedHikes().map { Set($0.map(\.id)) }
        return try await log.attachableHikes().filter { visible?.contains($0.id) ?? true }.map(\.ref)
    }

    public func current(_ ref: ContentRef) async throws -> ContentRef? {
        guard ref.module == module, ref.kind == .hike, ref.keyRef == .crk(objectID: ref.id) else { return nil }
        return try await attachable().first { $0.id == ref.id }
    }
}

/// Hikes count as workouts in Health (issue 304, answer 10). Health gets times, distance and climb only,
/// never the route.
extension HikingModule: ActivityProvider {
    public func activities(from start: Date, to end: Date) async -> [ActivityItem] {
        guard let log else { return [] }
        // The model knows about a deletion whose Undo period is still open.
        let hikes: [Hike]
        if let visible = await loadedHikes() { hikes = visible }
        else { hikes = await log.hikes() }
        return hikes.filter { $0.endedAt > start && $0.startedAt < end }.map { hike in
            ActivityItem(
                id: hike.id.uuidString, module: .hiking, kind: .hike, title: hike.title,
                start: hike.startedAt, end: hike.endedAt, seconds: hike.seconds, metres: hike.metres, climb: hike.climb
            )
        }
    }
}
