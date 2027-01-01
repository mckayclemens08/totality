import Foundation
import Testing
@testable import TotalityWeather

@MainActor @Suite struct StaleForecastTests {
    @Test("A day-old forecast shows only what's still ahead and says when it's from")
    func dayOld() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fetched = now.addingTimeInterval(-86_400)
        let forecast = Forecast(
            fetchedAt: fetched, timeZone: "UTC",
            now: Forecast.Now(temperature: 30, feelsLike: 30, condition: .rain, isDaylight: true, windSpeed: 0,
                              windDirection: 0, humidity: 50, uvIndex: 1, precipitation: 4),
            hours: (0..<48).map {
                Forecast.Hour(time: fetched.addingTimeInterval(Double($0) * 3600), temperature: 10, condition: .clear,
                              isDaylight: true, chance: 0, precipitation: 0, snowfall: 0)
            },
            days: [], alerts: [], air: nil, source: "Apple Weather"
        )
        let strip = forecast.hoursForStrip(at: now)
        #expect(strip.allSatisfy { $0.time > now.addingTimeInterval(-3600) })
        // Yesterday's observation isn't shown as now.
        #expect(strip.first?.temperature == 10 && strip.first?.condition == .clear)
        #expect(!NextHour.summary(of: forecast, at: now, units: WeatherUnits(temperature: .fahrenheit, speed: .mph)).isWet)
        #expect(WeatherHomeView.oldLine(forecast, at: now)?.hasPrefix("From ") == true)
    }
}
