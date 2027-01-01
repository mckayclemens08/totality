import Foundation

/// One day's weather as another module sees it, like the Calendar beside a day's events: the high, the low,
/// the conditions and the chance of rain or snow. It comes from the person's places, so it stays in memory
/// on this device and is never stored or sent (issue 203).
public struct DayForecast: Sendable, Hashable {
    /// The day it's for, as the start of that day in the place's own time zone.
    public let day: Date
    /// Where it's for, such as "Provo".
    public let place: String
    /// In the person's own unit, already rounded, such as 47.
    public let high: Int
    public let low: Int
    /// The unit `high` and `low` are in, "°F" or "°C".
    public let unit: String
    /// Words such as "Partly cloudy".
    public let conditions: String
    /// An SF Symbol for the conditions.
    public let systemImage: String
    /// From 0 to 100, or nil when there's no chance worth showing.
    public let chance: Int?
    /// The first change of weather that day, such as "Snow after 4 PM".
    public let change: String?

    public init(day: Date, place: String, high: Int, low: Int, unit: String, conditions: String, systemImage: String, chance: Int?,
                change: String? = nil) {
        self.change = change
        self.day = day
        self.place = place
        self.high = high
        self.low = low
        self.unit = unit
        self.conditions = conditions
        self.systemImage = systemImage
        self.chance = chance
    }

    /// What a chip beside a day says, such as "47° / 28° · 60%".
    public var short: String {
        let range = "\(high)° / \(low)°"
        guard let chance, chance >= 10 else { return range }
        return "\(range) · \(chance)%"
    }

    /// What VoiceOver says, such as "Provo: Partly cloudy, high 47, low 28, 60% chance of rain or snow".
    public var spoken: String {
        let base = "\(place): \(conditions), high \(high), low \(low)"
        guard let chance, chance >= 10 else { return base }
        return "\(base), \(chance)% chance of rain or snow"
    }
}

/// A module that can say what the weather will be on a day, from what it already has on the device. It never
/// fetches for the asker, so asking never sends anything anywhere (issue 203).
public protocol ForecastProvider: ContentHandler {
    /// Match the displayed calendar date to that same date in the forecast place's time zone.
    func forecast(on date: Date, in display: Calendar) async -> DayForecast?
}

extension ModuleRegistry {
    /// Every module that can say what the weather will be.
    public var forecasters: [any ForecastProvider] {
        handlers.compactMap { $0 as? any ForecastProvider }
    }

    /// The first answer for the day holding `date`, or nil when no module knows.
    public func forecast(on date: Date, in display: Calendar = .autoupdatingCurrent) async -> DayForecast? {
        for provider in forecasters {
            if let found = await provider.forecast(on: date, in: display) { return found }
        }
        return nil
    }
}

public enum PlaceForecastLocation: Hashable, Sendable {
    /// Only the event location fields, used on this device to match a saved place.
    case events([String])
    /// The start of the trail: its map point, independent of the device's current location.
    case trail(name: String, latitude: Double, longitude: Double)
}

public struct PlaceForecast: Hashable, Sendable {
    public let day: DayForecast
    public let temperature: Int
    public let currentConditions: String
    public let updatedAt: Date
    public let isCached: Bool

    public init(day: DayForecast, temperature: Int, currentConditions: String, updatedAt: Date, isCached: Bool) {
        self.day = day
        self.temperature = temperature
        self.currentConditions = currentConditions
        self.updatedAt = updatedAt
        self.isCached = isCached
    }
}

public enum PlaceForecastState: Hashable, Sendable {
    case ready(PlaceForecast)
    case stale(PlaceForecast)
    case missing(String)
    case outsideForecast(String)
    case noMatch
    case failed(String)
}

/// The weather at one hour.
public struct HourForecast: Sendable, Hashable {
    /// In the person's own unit, already rounded.
    public let temperature: Int
    public let conditions: String
    public let systemImage: String

    public init(temperature: Int, conditions: String, systemImage: String) {
        self.temperature = temperature
        self.conditions = conditions
        self.systemImage = systemImage
    }

    /// Such as "41° and clear".
    public var words: String { "\(temperature)° and \(conditions.lowercased())" }
}

public protocol PlaceForecastProvider: ForecastProvider {
    /// The hour holding `date` at that place, from what's already on the device. Never fetches.
    func cachedHour(for location: PlaceForecastLocation, at date: Date) async -> HourForecast?
    func cachedPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState
    /// This method is only for a press on Check weather or a refresh of that same place.
    func checkPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState
}

extension PlaceForecastProvider {
    public func cachedHour(for location: PlaceForecastLocation, at date: Date) async -> HourForecast? { nil }
}

extension ModuleRegistry {
    public var placeForecaster: (any PlaceForecastProvider)? {
        forecasters.lazy.compactMap { $0 as? any PlaceForecastProvider }.first
    }
}
