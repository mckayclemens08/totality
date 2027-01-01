#if DEBUG
import Foundation
import TotalityUI

extension WeatherModel {
    /// Invented weather for the mockup's three places, in memory only: a clear cold morning in Salt Lake City
    /// with snow coming, a clear night in London and rain in Seattle.
    public func applyDebugSample(at page: String? = nil) {
        debugPage = page
        // The model's own hour, so in the app the hours, the next two hours, the days and the warning are all
        // still ahead.
        let clock = self.now
        let morning = Date(timeIntervalSince1970: (clock().timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        let salt = Self.sample(
            at: morning, zone: "America/Denver", temps: [5.0, 5.8, 6.7, 6.2, 5.6, 4.4, 3.3, 1.5, 0.6, -0.4, -1.7],
            condition: { $0 >= 7 ? .snow : ($0 >= 4 ? .partlyCloudy : .clear) }, daylight: true, turns: true,
            alerts: [WeatherAlert(id: "sample-storm", event: "Winter storm warning", headline: "4 PM today to 9 AM Saturday, 8 to 12 inches",
                                  severity: .severe, ends: morning.addingTimeInterval(86_400),
                                  details: "Heavy snow above 6,000 feet, 8 to 12 inches. Travel in the canyons could be very difficult.",
                                  issuer: "National Weather Service")]
        )
        let london = Self.sample(at: morning, zone: "Europe/London", temps: [-2.2, -2.8, -3.3, -2.8, -2.2, -2.8],
                                 condition: { $0 >= 3 ? .cloudy : .clear }, daylight: false, alerts: [])
        let seattle = Self.sample(at: morning, zone: "America/Los_Angeles", temps: [11.1, 11, 10.6, 10, 9.4, 9],
                                  condition: { _ in .rain }, daylight: true, alerts: [])
        let samples: [(Int, String, String, Coordinate, Forecast)] = [
            (701, "Salt Lake City", "Utah, United States", Coordinate(latitude: 40.76, longitude: -111.89), salt),
            (702, "London", "England, United Kingdom", Coordinate(latitude: 51.51, longitude: -0.13), london),
            (703, "Seattle", "Washington, United States", Coordinate(latitude: 47.61, longitude: -122.33), seattle),
        ]
        places = samples.map { number, name, region, coordinate, forecast in
            WeatherPlace(id: UUID(uuidString: "00000000-0000-0000-0000-000000000\(number)")!,
                         name: name, region: region, coordinate: coordinate, timeZone: forecast.timeZone)
        }
        forecasts = Dictionary(uniqueKeysWithValues: zip(places, samples).map { place, sample in
            (place.id.uuidString, CachedForecast(name: place.name, forecast: sample.4, coordinate: place.coordinate))
        })
        selected = places.first?.id.uuidString
        if page == "wx-2" { selected = places[1].id.uuidString }
        if page == "wx-3" { selected = places[2].id.uuidString }
        phase = .ready
    }

    /// The page with nothing saved, still arriving, unreadable or without a connection, for photographing.
    public func applyDebugState(_ state: String) {
        if state == "offline" || state == "failed" { applyDebugSample() }
        debugState = state
        switch state {
        case "empty":
            (places, forecasts, selected, phase) = ([], [:], nil, .ready)
            locationAccess = .notAsked
        case "loading": phase = .loading
        default: break
        }
    }

    private static func sample(
        at now: Date, zone: String, temps: [Double], condition: (Int) -> WeatherCondition, daylight: Bool, turns: Bool = false,
        alerts: [WeatherAlert]
    ) -> Forecast {
        let hours = (0..<48).map { offset in
            // Past the first evening a turning day changes with its hours: snow, then clearing into a night.
            let turning = turns && offset > 10
            let clock = (9 + offset) % 24
            let sky = turning ? (clock < 15 ? .snow : clock < 18 ? .cloudy : clock < 21 ? .partlyCloudy : .clear)
                : condition(min(offset, 10))
            let temperature = turning ? -5 + 4 * sin(Double(clock - 8) * .pi / 12) : temps[min(offset, temps.count - 1)]
            return Forecast.Hour(time: now.addingTimeInterval(Double(offset) * 3600), temperature: temperature,
                                 condition: sky, isDaylight: turning ? (8..<17).contains(clock) : daylight && offset < 9,
                                 chance: sky.isWet ? (turning ? Double(40 + clock * 3) : 80) : 0,
                                 precipitation: sky.isWet ? 1.5 : 0, snowfall: sky.isSnow ? 2 : 0)
        }
        let days: [(Double, Double, WeatherCondition)] = [(7, -3, .snow), (-1, -8, .snow), (2, -10, .clear), (5, -6, .clear), (6, -4, .partlyCloudy), (3, -4, .cloudy)]
        return Forecast(
            fetchedAt: now, timeZone: zone,
            now: Forecast.Now(temperature: temps[0], feelsLike: temps[0] - 1.5, condition: condition(0), isDaylight: daylight,
                              windSpeed: 14.5, windDirection: 315, humidity: 42, uvIndex: 2, precipitation: condition(0).isWet ? 1.5 : 0),
            hours: hours,
            days: days.enumerated().map { offset, day in
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: zone) ?? .current
                let date = calendar.startOfDay(for: now).addingTimeInterval(Double(offset) * 86_400)
                return Forecast.Day(date: date, high: day.0, low: day.1, condition: day.2, chance: day.2.isWet ? 70 : 0,
                                    sunrise: date.addingTimeInterval(7.8 * 3600), sunset: date.addingTimeInterval(17.07 * 3600), uvMax: 2,
                                    windMax: 18, humidity: 45)
            },
            alerts: alerts,
            air: AirQuality(usIndex: 38, pm25: 7, pollen: [AirQuality.Pollen(name: "Grass", grains: 0)],
                            days: (1...4).map { day in
                                AirQuality.Day(date: now.addingTimeInterval(Double(day) * 86_400), usIndex: 30 + day * 9, pollen: [])
                            }),
            source: "Apple Weather"
        )
    }
}
#endif
