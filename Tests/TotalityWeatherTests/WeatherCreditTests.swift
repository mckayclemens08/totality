import Foundation
import Testing
import TotalityCore
@testable import TotalityWeather

/// The forecast page names who supplied what's on it (EXT-05).
@MainActor
@Suite struct WeatherCreditTests {
    @Test func theNationalWeatherServiceIsNamedOnlyWhereItsWarningsCanShow() async throws {
        let key = try ContentRootKey.generate()
        let http = FakeHTTP()
        let model = WeatherModel(
            book: WeatherPlaceBook(store: MemoryBlobStore(), rootKey: key), cache: ForecastCache(store: MemoryBlobStore(), rootKey: key),
            service: WeatherService(source: FakeSource(forecast: sampleForecast()), air: nil, alerts: NWSAlerts(http: http)),
            searcher: FakeSearcher(results: []), location: FakeLocation(access: .denied),
            defaults: UserDefaults(suiteName: "weather.credit.\(UUID())")!, now: { friday }
        )
        let seattle = WeatherPlace(name: "Seattle", region: "Washington", coordinate: Coordinate(latitude: 47.6, longitude: -122.33))
        let london = WeatherPlace(name: "London", region: "England", coordinate: Coordinate(latitude: 51.5, longitude: -0.12))
        _ = await model.add(seattle, refresh: false)
        _ = await model.add(london, refresh: false)
        let shown = model.shown
        let inSeattle = try #require(shown.first { $0.name == "Seattle" })
        let inLondon = try #require(shown.first { $0.name == "London" })

        var forecast = sampleForecast()
        forecast.air = nil
        forecast.alerts = []
        #expect(model.extraCredits(forecast, for: inSeattle) == "Alerts: National Weather Service")
        #expect(model.extraCredits(forecast, for: inLondon) == nil)
        // Apple Weather's own warnings abroad are not the US service's.
        forecast.alerts = [WeatherAlert(id: "a", event: "Flood Warning", headline: "", severity: .severe, ends: nil, details: "", issuer: "Met Office")]
        #expect(model.extraCredits(forecast, for: inLondon) == nil)
    }
}
