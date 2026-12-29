#if DEBUG
import Foundation
import TotalityUI

extension WeatherModel {
    /// Seeds the approved mockup's sample Weather (`41°`, `Snow at 4 PM`, `Salt Lake City`, 6 hourly slots) in memory only.
    public func applyDebugSample() {
        let zone = "America/Denver"
        let morning = Date(timeIntervalSince1970: 1_766_678_400) // 9 AM in Salt Lake City
        self.now = { morning }
        let now = morning
        let temperatures = [5.0, 5.8, 6.7, 6.2, 5.6, 4.4, 3.3, 1.5, 0.6, -0.4, -1.7]
        let hours = temperatures.enumerated().map { offset, temperature in
            Forecast.Hour(time: now.addingTimeInterval(Double(offset) * 3600),
                          temperature: temperature,
                          condition: offset >= 7 ? .snow : (offset >= 4 ? .partlyCloudy : .clear),
                          isDaylight: offset < 9, chance: offset >= 7 ? 80 : 10,
                          precipitation: offset >= 7 ? 1.5 : 0, snowfall: offset >= 7 ? 2 : 0)
        }
        let forecast = Forecast(
            fetchedAt: now,
            timeZone: zone,
            now: Forecast.Now(
                temperature: 5.0, // ~41°F
                feelsLike: 3.5,
                condition: .clear,
                isDaylight: true,
                windSpeed: 10,
                windDirection: 210,
                humidity: 48,
                uvIndex: 3,
                precipitation: 0
            ),
            minutes: [],
            hours: hours,
            days: [
                Forecast.Day(date: now, high: 7.0, low: -2.0, condition: .snow, chance: 70, sunrise: nil, sunset: nil, uvMax: 3),
            ],
            source: "Open-Meteo"
        )
        let place = WeatherPlace(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000701")!,
            name: "Salt Lake City",
            region: "Utah, United States",
            coordinate: Coordinate(latitude: 40.76, longitude: -111.89),
            timeZone: zone
        )
        places = [place]
        selected = place.id.uuidString
        forecasts = [place.id.uuidString: CachedForecast(name: place.name, forecast: forecast, coordinate: place.coordinate)]
        phase = .ready
    }
}
#endif
