import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite("Stage 3 Home & Search")
struct Stage3HomeTests {
    @Test("Fixed Home matches approved order without Web, Ask, or Groups tiles")
    func fixedHomeOrder() {
        #expect(FixedHomeLayout.hero == .reader)
        #expect(FixedHomeLayout.sections.map(\.title) == ["Today", "Friends", "Outside", "Anytime"])
        #expect(FixedHomeLayout.allModules == [
            .reader,
            .messages, .calendar, .tasks, .mail,
            .social, .photos, .contacts,
            .weather, .hiking, .health,
            .player, .news, .clock,
        ])
        #expect(!FixedHomeLayout.allModules.contains(.web))
        #expect(!FixedHomeLayout.allModules.contains(.ai))
        #expect(!FixedHomeLayout.allModules.contains(.groups))
        #expect(Set(FixedHomeLayout.allModules).count == FixedHomeLayout.allModules.count)
    }

    @MainActor
    @Test("A legacy hidden list and custom order cannot hide or reorder fixed tiles")
    func ignoresOldHomeChoices() {
        let home = HomeView(modules: Array(ModuleEntry.all.reversed()),
                            removed: Set(FixedHomeLayout.allModules), onOpen: { _ in })
        #expect(home.modules.map(\.id) == FixedHomeLayout.allModules)
    }

    @Test("AppUnits mirrors into Weather and Health defaults")
    func appUnitsMirrorsAcrossModules() throws {
        let suite = "stage3-units-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let units = AppUnits(distance: .kilometers, temperature: .celsius, weight: .kg, wind: .kmh)
        units.store(in: defaults)

        #expect(AppUnits.stored(in: defaults) == units)
        #expect(units.summary == "Kilometers, °C")

        let weatherData = try #require(defaults.data(forKey: AppUnits.weatherDefaultsKey))
        let weatherJSON = try JSONDecoder().decode([String: String].self, from: weatherData)
        #expect(weatherJSON["temperature"] == "celsius")
        #expect(weatherJSON["speed"] == "kmh")

        let healthData = try #require(defaults.data(forKey: AppUnits.healthDefaultsKey))
        let healthJSON = try JSONDecoder().decode([String: String].self, from: healthData)
        #expect(healthJSON["mass"] == "kg")
        #expect(units.fullSummary == "Kilometers, °C, kg, km/h")
        defaults.set(try JSONEncoder().encode(["mass": "lb", "energy": "kJ", "length": "cm"]), forKey: AppUnits.healthDefaultsKey)
        var updated = AppUnits.stored(in: defaults)
        #expect(updated.weight == .lb)
        updated.wind = .mph
        updated.store(in: defaults)
        let saved = try #require(defaults.data(forKey: AppUnits.healthDefaultsKey))
        #expect(try JSONDecoder().decode([String: String].self, from: saved) == ["mass": "lb", "energy": "kJ", "length": "cm"])
        #expect(AppUnits.stored(in: defaults).fullSummary == "Kilometers, °C, lb, mph")
    }

    @MainActor
    @Test("SearchModel keeps query, results, and scroll place until reset")
    func searchPreservesWordsAndScrollPlace() async {
        struct StubSearcher: ModuleSearcher {
            let module: ModuleID = .reader
            let kinds: Set<ContentKind> = []
            func search(_ query: String) async throws -> [SearchHit] {
                [SearchHit(module: .reader, itemID: "doc-1", title: "Permit \(query)")]
            }
        }
        let search = UniversalSearch(searchers: [StubSearcher()])
        let model = SearchModel(search: search, pause: .zero)
        model.query = "uintas"
        for _ in 0..<400 where model.phase != .finished {
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(model.query == "uintas")
        #expect(model.results.groups.first?.hits.first?.title == "Permit uintas")
        model.lastScrollID = "reader:doc-1"
        #expect(model.lastScrollID == "reader:doc-1")

        model.reset()
        #expect(model.query.isEmpty)
        #expect(model.results.groups.isEmpty)
        #expect(model.lastScrollID == nil)
    }

    @MainActor
    @Test("HomePillBar keeps frosted rules with 5-icon bar")
    func pillBarFrosted() {
        #expect(HomePillBar.isFrosted(offset: 0, previous: 120, wasFrosted: false))
        #expect(!HomePillBar.isFrosted(offset: 200, previous: 100, wasFrosted: true))
    }
}
