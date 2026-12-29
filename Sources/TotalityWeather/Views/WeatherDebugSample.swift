#if DEBUG
import Foundation
import TotalityUI

extension WeatherModel {
    /// Seeds the approved mockup's sample Weather (`41°`, `Snow at 4 PM`, `Salt Lake City`, 6 hourly slots) in memory only.
    public func applyDebugSample() {
        let now = Date()
        let zone = TimeZone.current.identifier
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
            hours: [
                Forecast.Hour(time: now, temperature: 5.0, condition: .clear, isDaylight: true, chance: 0, precipitation: 0, snowfall: 0),
                Forecast.Hour(time: now.addingTimeInterval(3_600 * 1), temperature: 6.7, condition: .clear, isDaylight: true, chance: 0, precipitation: 0, snowfall: 0),
                Forecast.Hour(time: now.addingTimeInterval(3_600 * 2), temperature: 5.6, condition: .partlyCloudy, isDaylight: true, chance: 10, precipitation: 0, snowfall: 0),
                Forecast.Hour(time: now.addingTimeInterval(3_600 * 3), temperature: 3.3, condition: .partlyCloudy, isDaylight: true, chance: 20, precipitation: 0, snowfall: 0),
                Forecast.Hour(time: now.addingTimeInterval(3_600 * 4), temperature: 0.6, condition: .snow, isDaylight: true, chance: 70, precipitation: 1.5, snowfall: 2.0),
                Forecast.Hour(time: now.addingTimeInterval(3_600 * 5), temperature: -1.7, condition: .snow, isDaylight: false, chance: 80, precipitation: 2.0, snowfall: 3.0),
            ],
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
