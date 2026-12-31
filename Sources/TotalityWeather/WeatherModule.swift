import Foundation
import TotalityCore

/// Weather's entry in the registry. It meets other modules only here: refresh, search, and the day's
/// forecast that the Calendar shows beside a day (issue 203, section 5).
public struct WeatherModule: ContentHandler {
    public let module = ModuleID.weather
    public let kinds: Set<ContentKind> = [.weatherPlaces]
    private let book: WeatherPlaceBook?
    private let cache: ForecastCache?
    private let checkSource: (any ForecastSource)?
    private let units: @Sendable () -> WeatherUnits
    private let here: @MainActor @Sendable () -> (allowed: Bool, coordinate: Coordinate?)
    private let now: @Sendable () -> Date
    private let refresh: @Sendable () async -> Void

    /// `refresh` brings Weather up to date, quietly. `units` is the person's choice of °F or °C.
    public init(
        book: WeatherPlaceBook?, cache: ForecastCache?, checkSource: (any ForecastSource)? = nil,
        units: @escaping @Sendable () -> WeatherUnits = { WeatherUnits(locale: .autoupdatingCurrent) },
        here: @escaping @MainActor @Sendable () -> (allowed: Bool, coordinate: Coordinate?) = { (false, nil) },
        now: @escaping @Sendable () -> Date = Date.init,
        refresh: @escaping @Sendable () async -> Void = {}
    ) {
        self.book = book
        self.cache = cache
        self.checkSource = checkSource
        self.units = units
        self.here = here
        self.now = now
        self.refresh = refresh
    }
}

/// The app keeps Weather fresh before it's opened, through `AppRefresh`.
extension WeatherModule: ModuleRefresher {
    public func refreshAhead() async {
        await refresh()
    }
}

/// Finds a saved place by name. Reads only what's sealed on this device; nothing searched for is sent.
extension WeatherModule: ModuleSearcher {
    public func search(_ query: String) async throws -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard let book, !terms.isEmpty else { return [] }
        let places = await book.load().places
        try Task.checkCancellation()
        let units = units()
        var hits: [SearchHit] = []
        for place in places {
            let text = "\(place.name) \(place.region)"
            guard terms.allSatisfy({ SearchText.find($0, in: text) != nil }) else { continue }
            var detail = place.region
            if let cached = await cache?.read(place.id.uuidString) {
                detail = "\(units.temp(cached.forecast.now.temperature)) \(cached.forecast.now.condition.name)"
            }
            hits.append(SearchHit(module: .weather, itemID: place.id.uuidString, title: place.name, detail: detail.isEmpty ? nil : detail))
        }
        return hits
    }
}

/// A day's forecast for the Calendar, from the last forecast on the device: where the person is if it's
/// shown, else their first saved place. Asking never fetches, so nothing is sent.
extension WeatherModule: ForecastProvider {
    public func forecast(on date: Date, in display: Calendar = .autoupdatingCurrent) async -> DayForecast? {
        guard let cache else { return nil }
        let current = now()
        if var cached = await cache.read(ForecastCache.here), Self.isFresh(cached, at: current) {
            let location = await here()
            if location.allowed, location.coordinate == nil || location.coordinate?.rough == cached.coordinate {
                if location.coordinate == nil { cached.name += " · Last known location" }
                if let forecast = Self.day(cached, on: date, in: display, units: units()) { return forecast }
            }
        }
        guard let first = await book?.load().places.first, let cached = await cache.read(first.id.uuidString),
              Self.isFresh(cached, at: current),
              cached.coordinate.map({ $0 == first.coordinate.rough }) ?? (cached.name == first.name) else { return nil }
        return Self.day(cached, on: date, in: display, units: units())
    }

    private static func isFresh(_ cached: CachedForecast, at now: Date) -> Bool {
        let age = now.timeIntervalSince(cached.forecast.fetchedAt)
        return age >= 0 && age < WeatherModel.freshFor
    }

    static func day(_ cached: CachedForecast, on date: Date, in display: Calendar = .autoupdatingCurrent, units: WeatherUnits) -> DayForecast? {
        let forecast = cached.forecast
        // The day the person means, in their own time, matched to the place's day of the same date.
        let wanted = display.dateComponents([.year, .month, .day], from: date)
        guard let day = forecast.days.first(where: { forecast.calendar.dateComponents([.year, .month, .day], from: $0.date) == wanted }) else { return nil }
        let chance = Int(day.chance.rounded())
        return DayForecast(
            day: day.date, place: cached.name, high: units.degrees(day.high), low: units.degrees(day.low),
            unit: units.temperature.symbol, conditions: day.condition.name, systemImage: day.condition.systemImage(),
            chance: chance >= 10 ? chance : nil, change: firstChange(forecast, on: day.date)
        )
    }

    /// The first time that day, from 6 AM, that rain or snow starts or stops.
    static func firstChange(_ forecast: Forecast, on day: Date) -> String? {
        let calendar = forecast.calendar
        let hours = forecast.hours.filter {
            calendar.isDate($0.time, inSameDayAs: day) && calendar.component(.hour, from: $0.time) >= 6
        }
        func isWet(_ hour: Forecast.Hour) -> Bool { hour.chance >= 50 }
        guard let first = hours.first, let turn = hours.first(where: { isWet($0) != isWet(first) }) else { return nil }
        let wet = isWet(first) ? first : turn
        let kind = wet.condition.isSnow || wet.snowfall > 0 ? "Snow" : "Rain"
        let when = WeatherClock.hour(turn.time, in: calendar.timeZone)
        return isWet(first) ? "\(kind) until \(when)" : "\(kind) after \(when)"
    }
}

extension WeatherModule: PlaceForecastProvider {
    /// A place-aware card can identify a slightly older forecast, with a separate stale state.
    static let placeForecastLifetime: TimeInterval = 3 * 60 * 60
    static let trailMatchDistance: Double = 5_000

    public func cachedHour(for location: PlaceForecastLocation, at date: Date) async -> HourForecast? {
        guard let places = await book?.connectionPlaces(), let target = Self.target(for: location, among: places),
              let id = target.id, let cached = await cache?.read(id.uuidString),
              cached.coordinate.map({ $0 == target.coordinate.rough }) ?? (cached.name == target.name),
              (0..<Self.placeForecastLifetime).contains(now().timeIntervalSince(cached.forecast.fetchedAt)),
              let hour = cached.forecast.hours.last(where: { $0.time <= date }),
              date.timeIntervalSince(hour.time) < 3_600 else { return nil }
        return HourForecast(temperature: units().degrees(hour.temperature), conditions: hour.condition.name,
                            systemImage: hour.condition.systemImage())
    }

    public func cachedPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState {
        guard let places = await book?.connectionPlaces() else { return .noMatch }
        guard let target = Self.target(for: location, among: places) else { return .noMatch }
        guard let id = target.id, var cached = await cache?.read(id.uuidString),
              cached.coordinate.map({ $0 == target.coordinate.rough }) ?? (cached.name == target.name),
              now() >= cached.forecast.fetchedAt else { return .missing(target.name) }
        cached.name = target.name
        guard let result = snapshot(cached, location: location, date: date, display: display, cached: true) else {
            return .outsideForecast(target.name)
        }
        return now().timeIntervalSince(result.updatedAt) > Self.placeForecastLifetime ? .stale(result) : .ready(result)
    }

    public func checkPlaceForecast(for location: PlaceForecastLocation, on date: Date, in display: Calendar) async -> PlaceForecastState {
        guard let places = await book?.connectionPlaces() else { return .noMatch }
        guard let target = Self.target(for: location, among: places) else { return .noMatch }
        guard let checkSource else { return .failed(target.name) }
        do {
            try Task.checkCancellation()
            var forecast = try await checkSource.forecast(at: target.coordinate.rough)
            try Task.checkCancellation()
            // A removed or moved saved place cannot lend its label to a result that just came back.
            guard let currentPlaces = await book?.connectionPlaces(), Self.target(for: location, among: currentPlaces) == target else { return .noMatch }
            if let zone = target.timeZone, TimeZone(identifier: zone) != nil, forecast.source != OpenMeteoSource.sourceName {
                forecast.timeZone = zone
            }
            let value = CachedForecast(name: target.name, forecast: forecast, coordinate: target.coordinate.rough)
            if let result = snapshot(value, location: location, date: date, display: display, cached: false) { return .ready(result) }
            return .outsideForecast(target.name)
        } catch {
            return .failed(target.name)
        }
    }

    private func snapshot(_ value: CachedForecast, location: PlaceForecastLocation, date: Date, display: Calendar, cached: Bool) -> PlaceForecast? {
        let units = units()
        let calendar: Calendar
        if case .trail = location { calendar = value.forecast.calendar } else { calendar = display }
        guard let day = Self.day(value, on: date, in: calendar, units: units) else { return nil }
        return PlaceForecast(day: day, temperature: units.degrees(value.forecast.now.temperature),
                             currentConditions: value.forecast.now.condition.name, updatedAt: value.forecast.fetchedAt, isCached: cached)
    }

    struct Target: Equatable {
        let id: UUID?
        let name: String
        let coordinate: Coordinate
        let timeZone: String?

        init(_ place: WeatherPlace) {
            id = place.id
            name = place.name
            coordinate = place.coordinate
            timeZone = place.timeZone
        }

        init(trailName: String, coordinate: Coordinate) {
            id = nil
            name = trailName
            self.coordinate = coordinate
            timeZone = nil
        }
    }

    static func target(for location: PlaceForecastLocation, among places: [WeatherPlace]) -> Target? {
        switch location {
        case .events(let locations):
            let matches = locations.map { eventPlace($0, among: places) }
            guard let first = matches.first ?? nil, matches.allSatisfy({ $0?.id == first.id }) else { return nil }
            return Target(first)
        case .trail(let name, let latitude, let longitude):
            let point = Coordinate(latitude: latitude, longitude: longitude)
            guard point.isValid else { return nil }
            let nearby = places.map { ($0, distance(from: point, to: $0.coordinate)) }
                .filter { $0.1 <= trailMatchDistance }
                .sorted { ($0.1, $0.0.id.uuidString) < ($1.1, $1.0.id.uuidString) }
            if let closest = nearby.first { return Target(closest.0) }
            return Target(trailName: name, coordinate: point)
        }
    }

    private static func eventPlace(_ location: String, among places: [WeatherPlace]) -> WeatherPlace? {
        let components = location.split(whereSeparator: { $0 == "," || $0.isNewline }).map { words(String($0)) }
        let exact = places.filter { place in
            let name = words(place.name)
            return !name.isEmpty && components.contains(name)
        }
        let found = exact.isEmpty ? places.filter { place in
            let name = words(place.name)
            return !name.isEmpty && components.first?.starts(with: name) == true
        } : exact
        let regionMatches = found.filter { place in
            let city = words(place.name)
            let cityIndex = components.lastIndex(of: city) ?? 0
            let qualifiers = components.dropFirst(cityIndex + 1).compactMap { part -> String? in
                let name = part.prefix { $0.first?.isNumber != true }.joined(separator: " ")
                return name.isEmpty ? nil : regionName(name)
            }
            let region = Set(place.region.split(separator: ",").map { regionName(words(String($0)).joined(separator: " ")) })
            let suffix = components[cityIndex].dropFirst(city.count).joined(separator: " ")
            let attachedRegion = !suffix.isEmpty && (stateNames[suffix] != nil
                || stateNames.values.contains(suffix) || region.contains(regionName(suffix)))
            return qualifiers.allSatisfy(region.contains) && (!attachedRegion || region.contains(regionName(suffix)))
        }
        return regionMatches.count == 1 ? regionMatches.first : nil
    }

    private static func regionName(_ name: String) -> String {
        if ["us", "usa", "u s", "u s a"].contains(name) { return "united states" }
        return stateNames[name] ?? name
    }

    private static let stateNames = [
        "al": "alabama", "ak": "alaska", "az": "arizona", "ar": "arkansas", "ca": "california",
        "co": "colorado", "ct": "connecticut", "de": "delaware", "dc": "district of columbia",
        "fl": "florida", "ga": "georgia", "hi": "hawaii", "id": "idaho", "il": "illinois",
        "in": "indiana", "ia": "iowa", "ks": "kansas", "ky": "kentucky", "la": "louisiana",
        "me": "maine", "md": "maryland", "ma": "massachusetts", "mi": "michigan", "mn": "minnesota",
        "ms": "mississippi", "mo": "missouri", "mt": "montana", "ne": "nebraska", "nv": "nevada",
        "nh": "new hampshire", "nj": "new jersey", "nm": "new mexico", "ny": "new york",
        "nc": "north carolina", "nd": "north dakota", "oh": "ohio", "ok": "oklahoma", "or": "oregon",
        "pa": "pennsylvania", "ri": "rhode island", "sc": "south carolina", "sd": "south dakota",
        "tn": "tennessee", "tx": "texas", "ut": "utah", "vt": "vermont", "va": "virginia",
        "wa": "washington", "wv": "west virginia", "wi": "wisconsin", "wy": "wyoming"
    ]

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .autoupdatingCurrent)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func distance(from a: Coordinate, to b: Coordinate) -> Double {
        let radians = Double.pi / 180
        let latitude = (b.latitude - a.latitude) * radians
        let longitude = (b.longitude - a.longitude) * radians
        let value = pow(sin(latitude / 2), 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * pow(sin(longitude / 2), 2)
        return 2 * 6_371_000 * asin(sqrt(min(1, max(0, value))))
    }
}
