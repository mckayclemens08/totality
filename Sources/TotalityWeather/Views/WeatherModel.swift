import CoreLocation
import Foundation
import Observation
import TotalityCore

/// Weather's state: the saved places, where the person is if they allow it, and the last forecast for each.
/// What shows comes from the sealed cache at once; `refresher` brings it up to date quietly.
@MainActor
@Observable
public final class WeatherModel {
    public enum Phase: Equatable {
        case loading, ready, failed
    }

    /// One place on the screen: where the person is, or a saved place.
    public struct Shown: Identifiable, Equatable {
        public let key: String
        public let name: String
        public let isHere: Bool
        public let place: WeatherPlace?

        public var id: String { key }
    }

    /// How old a forecast may be before the automatic refresh fetches again. Keeps one person well inside
    /// the free limits: Open-Meteo's 10,000 calls a day and WeatherKit's 500,000 a month.
    public nonisolated static let freshFor: TimeInterval = 15 * 60
    /// How many places are fetched at once.
    static let together = 3
    static let useLocationKey = "weather.useLocation"
    static let askedKey = "weather.askedForLocation"
    static let alertsKey = "weather.alerts"
    static let rainKey = "weather.rainAlerts"
    static let rainToldKey = "weather.rainTold"

    public private(set) var alertRevision = 0
    public internal(set) var phase = Phase.loading {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var places: [WeatherPlace] = [] {
        didSet { if places != oldValue { alertRevision += 1 } }
    }
    public internal(set) var forecasts: [String: CachedForecast] = [:] {
        didSet { if forecasts != oldValue { alertRevision += 1 } }
    }
    public private(set) var calendarForecastRevision = UUID()
    /// Where the person is, rounded, in memory only.
    public private(set) var here: Coordinate?
    public internal(set) var locationAccess: LocationAccess {
        didSet { if locationAccess != oldValue { alertRevision += 1 } }
    }
    /// The place being looked at, by key.
    public var selected: String?
    /// A saved place asked for from search, opened next time the screen shows.
    public var requestedPlace: UUID?
    public var requestedAlert: String?
    var notice: String?
    /// Which state a debug route asked to see. Never set in a release build.
    @ObservationIgnored var debugState: String?
    #if DEBUG
    /// A mockup id to open once, from `-show weather -at`.
    var debugPage: String?
    #endif
    private var openedExplicitly = false
    public var units: WeatherUnits {
        didSet { units.store(in: defaults) }
    }
    /// Whether a new severe alert for a place makes a notification on this iPhone.
    /// The Notifications page's switches for warnings and advisories, and whether quiet hours are on.
    @ObservationIgnored public var alertChoices: @MainActor (Date) -> WeatherAlertChoices = { date in
        let hub = NotificationHub.shared
        return WeatherAlertChoices(
            warnings: hub.allows(NotificationHub.weatherWarnings), advisories: hub.allows(NotificationHub.weatherAdvisories),
            quietNow: hub.preferences.isQuiet(at: date)
        )
    }

    /// Whether rain starting within the hour makes a notification too.
    /// iOS said no to notifications, so the alert switches can't stay on.
    public private(set) var notificationsRefused = false
    public var rainAlertsOn: Bool {
        didSet { defaults.set(rainAlertsOn, forKey: Self.rainKey) }
    }
    public var alertsOn: Bool {
        didSet { defaults.set(alertsOn, forKey: Self.alertsKey) }
    }
    public let refresher = Refresher()

    @ObservationIgnored private var book: WeatherPlaceBook?
    @ObservationIgnored private var cache: ForecastCache?
    @ObservationIgnored public let service: WeatherService
    @ObservationIgnored private let searcher: any PlaceSearcher
    @ObservationIgnored private let location: (any WeatherLocating)?
    @ObservationIgnored private let notices: (any WeatherAlertNotifying)?
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var now: @Sendable () -> Date
    @ObservationIgnored private var placesRecord = WeatherPlaces()
    @ObservationIgnored private var forceNext = false
    @ObservationIgnored private var namedHere: (coordinate: Coordinate, name: String)?

    public init(
        book: WeatherPlaceBook?, cache: ForecastCache?, service: WeatherService, searcher: any PlaceSearcher,
        location: (any WeatherLocating)?, notices: (any WeatherAlertNotifying)? = nil,
        defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.book = book
        self.cache = cache
        self.service = service
        self.searcher = searcher
        self.location = location
        self.notices = notices
        self.defaults = defaults
        self.now = now
        units = WeatherUnits.stored(in: defaults)
        alertsOn = defaults.object(forKey: Self.alertsKey) as? Bool ?? false
        rainAlertsOn = defaults.bool(forKey: Self.rainKey)
        locationAccess = location?.access ?? .denied
        refresher.add("weather", limit: .seconds(40)) { [weak self] in
            await self?.fetch() ?? .done
        }
    }

    // MARK: What shows

    static let noLocationLine = "Couldn't find your location. Try again."
    private var cannotLocate = false

    /// Whether to show where the person is: they allowed it and didn't turn it off here.
    public var usesLocation: Bool {
        locationAccess == .allowed && (defaults.object(forKey: Self.useLocationKey) as? Bool ?? true)
    }

    /// What Weather already knows, without requesting a location for Calendar.
    public var calendarLocation: (allowed: Bool, coordinate: Coordinate?) {
        let allowed = location?.access == .allowed && usesLocation
        return (allowed, allowed ? here : nil)
    }

    /// Where the person is first, if they allow it, then the saved places in their order.
    public var shown: [Shown] {
        var list: [Shown] = []
        if usesLocation {
            let name = namedHere?.name ?? forecasts[ForecastCache.here]?.name ?? "Current location"
            list.append(Shown(key: ForecastCache.here, name: name, isHere: true, place: nil))
        }
        list += places.map { Shown(key: $0.id.uuidString, name: $0.name, isHere: false, place: $0) }
        return list
    }

    public var isEmpty: Bool { shown.isEmpty }

    /// The place being looked at, or the first.
    public var current: Shown? {
        shown.first { $0.key == selected } ?? shown.first
    }

    public func forecast(for shown: Shown) -> Forecast? {
        let cachedHere = forecasts[ForecastCache.here]
        if usesLocation, let coordinate = here ?? cachedHere?.coordinate,
           let name = namedHere?.name ?? cachedHere?.name,
           let match = savedPlace(matching: name, near: coordinate), shown.isHere {
            return forecasts[match.id.uuidString]?.forecast
                ?? (cachedHere?.coordinate == coordinate ? cachedHere?.forecast : nil)
        }
        return forecasts[shown.key]?.forecast
    }

    /// What else is on the page and who it came from. The National Weather Service is named wherever its US
    /// warnings show or could, and nowhere outside the United States.
    func extraCredits(_ forecast: Forecast, for shown: Shown) -> String? {
        let coordinate = places.first { $0.id.uuidString == shown.key }?.coordinate
            ?? (shown.isHere ? here ?? forecasts[ForecastCache.here]?.coordinate : nil)
        var credits: [String] = []
        if forecast.air != nil { credits.append("Air quality: Open-Meteo") }
        if service.alerts != nil, coordinate?.rough.isInUnitedStates == true {
            credits.append("Alerts: National Weather Service")
        }
        return credits.isEmpty ? nil : credits.joined(separator: " · ")
    }

    /// The reverse geocoder names the city, while the saved coordinate is usually its centre.
    private func savedPlace(matching name: String, near coordinate: Coordinate) -> WeatherPlace? {
        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return places.compactMap { place -> (place: WeatherPlace, distance: CLLocationDistance)? in
            if place.coordinate.rough == coordinate.rough { return (place, 0) }
            guard place.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return nil }
            let center = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
            let distance = origin.distance(from: center)
            return distance <= 3_000 ? (place, distance) : nil
        }.min { $0.distance < $1.distance }?.place
    }

    /// Whether Weather should ask for the location when it opens: only the first time, and only in front.
    public var shouldAskForLocation: Bool {
        location != nil && locationAccess == .notAsked && !defaults.bool(forKey: Self.askedKey)
    }

    /// The privacy line under the forecast. It says only what's literally true (rule 5).
    public var privacyLine: String {
        let recipients = Self.list(service.recipients)
        let naming = usesLocation ? " Apple names where you are from the same rough location." : ""
        return "Your places are end-to-end encrypted. To get a forecast, a rough location is sent to \(recipients).\(naming)"
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    /// The oldest forecast showing, for "Updated 25 min ago" and the offline line.
    public var updatedAt: Date? {
        shown.compactMap { forecast(for: $0)?.fetchedAt }.min()
    }

    /// The line to show when the last refresh didn't work, in Weather's own words.
    public var problemLine: String? {
        if debugState == "offline" { return Refresher.offlineLine }
        if debugState == "failed" { return "The forecast didn’t answer." }
        // With no forecast to show, the first failure is said straight away.
        let empty = shown.contains { forecast(for: $0) == nil }
        guard let problem = refresher.problem ?? (empty ? refresher.lastProblem : nil) else { return nil }
        if problem == Refresher.offlineLine {
            guard let updatedAt else { return "You're offline. Weather will show once you're back online." }
            return "You're offline. This forecast is from \(WeatherClock.time(updatedAt, in: .current))."
        }
        return problem
    }

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        guard let first = shown.first else { return ModuleGlance(lines: ["Add a place to see its weather"], isQuiet: true) }
        guard let forecast = forecast(for: first) else { return ModuleGlance(lines: [first.name, "Getting the forecast"], isQuiet: true) }
        var lines = ["\(first.name) · \(units.temp(forecast.now.temperature)) \(forecast.now.condition.name)"]
        if let today = forecast.today(at: now()) {
            lines.append("H \(units.temp(today.high))  L \(units.temp(today.low))")
        }
        lines.append(NextHour.summary(of: forecast, at: now(), units: units).headline)
        return ModuleGlance(lines: lines)
    }

    // MARK: Loading

    /// Reads the saved places and the cached forecasts, so the screen shows at once.
    public func load() async {
        guard let book, let cache else {
            phase = .failed
            return
        }
        placesRecord = await book.load()
        places = placesRecord.places
        var found: [String: CachedForecast] = [:]
        for key in [ForecastCache.here] + places.map(\.id.uuidString) {
            if let cached = await cache.read(key) { found[key] = cached }
        }
        forecasts = found
        locationAccess = location?.access ?? .denied
        phase = .ready
        calendarForecastRevision = UUID()
    }

    /// Reads the places again, after a sync may have brought another device's.
    public func reload() async {
        guard let book, phase == .ready else { return }
        let stored = await book.load()
        guard stored != placesRecord else { return }
        placesRecord = WeatherPlaces.merged(stored, placesRecord)
        places = placesRecord.places
        for place in places where forecasts[place.id.uuidString] == nil {
            if let cached = await cache?.read(place.id.uuidString) { forecasts[place.id.uuidString] = cached }
        }
        calendarForecastRevision = UUID()
    }

    /// Lets go of the sealed stores, for a key change. Nothing is deleted.
    public func stopForKeyChange() async {
        requestedPlace = nil
        requestedAlert = nil
        await book?.close()
        await cache?.close()
        book = nil
        cache = nil
        places = []
        placesRecord = WeatherPlaces()
        forecasts = [:]
        here = nil
        namedHere = nil
        selected = nil
        notice = nil
        phase = .loading
    }

    /// The person pulled down: fetch every place now, however fresh.
    public func pull() async {
        forceNext = true
        await refresher.refresh(.pulled)
    }

    // MARK: Fetching

    /// Every place together, a few at a time, so the source can't tell which one is being looked at. Fresh
    /// forecasts aren't fetched again unless the person pulled down.
    func fetch() async -> RefreshOutcome {
        guard phase == .ready, cache != nil else { return .done }
        defer { calendarForecastRevision = UUID() }
        let force = forceNext
        forceNext = false
        locationAccess = location?.access ?? .denied

        var targets: [(key: String, name: String, coordinate: Coordinate, timeZone: String?)] = []
        var moved = false
        var sharedPlaceKey: String?
        var found = usesLocation ? await location?.roughLocation() : nil
        var foundName: String?
        if usesLocation, let location, let place = found {
            foundName = namedHere?.coordinate == place ? namedHere?.name : await location.name(of: place) ?? "Current location"
        }
        // Location was turned off while iOS was looking.
        if !usesLocation { found = nil }
        // Location is on, but iOS couldn't say where this is.
        cannotLocate = usesLocation && found == nil
        if let found, let name = foundName {
            // Where the person is moved: that one has to be fetched again.
            moved = here != found
            namedHere = (found, name)
            here = found
            if moved { calendarForecastRevision = UUID() }
            sharedPlaceKey = savedPlace(matching: name, near: found)?.id.uuidString
            targets.append((ForecastCache.here, name, found, nil))
        }
        targets += places.map { ($0.id.uuidString, $0.name, $0.coordinate, $0.timeZone) }
        let missing = cannotLocate && shown.first.flatMap(forecast(for:)) == nil
        guard !targets.isEmpty else { return missing ? .failed(Self.noLocationLine) : .done }

        // The current page reads a shared forecast from the saved city's own cache entry.
        let requests = sharedPlaceKey == nil ? targets : targets.filter { $0.key != ForecastCache.here }
        let date = now()
        let stale = requests.contains { target in
            guard let cached = forecasts[target.key] else { return true }
            return date.timeIntervalSince(cached.forecast.fetchedAt) >= Self.freshFor
                || cached.name != target.name || cached.coordinate != target.coordinate.rough
        }
        guard force || stale || moved else { return missing ? .failed(Self.noLocationLine) : .done }

        var results: [String: Result<Forecast, Error>] = [:]
        for batch in stride(from: 0, to: requests.count, by: Self.together).map({ Array(requests[$0..<min($0 + Self.together, requests.count)]) }) {
            await withTaskGroup(of: (String, Result<Forecast, Error>).self) { group in
                for target in batch where target.key != ForecastCache.here || usesLocation {
                    group.addTask { [service] in
                        do {
                            var forecast = try await service.forecast(at: target.coordinate)
                            if let zone = target.timeZone, TimeZone(identifier: zone) != nil, forecast.source != OpenMeteoSource.sourceName {
                                forecast.timeZone = zone
                            }
                            return (target.key, .success(forecast))
                        } catch {
                            return (target.key, .failure(error))
                        }
                    }
                }
                for await (key, result) in group { results[key] = result }
            }
        }

        var failures: [Error] = []
        var fresh: [(place: String, key: String, alert: WeatherAlert)] = []
        for target in requests where target.key != ForecastCache.here || usesLocation {
            switch results[target.key] {
            case .success(let forecast):
                let cached = CachedForecast(name: target.name, forecast: forecast, coordinate: target.coordinate.rough)
                forecasts[target.key] = cached
                try? await cache?.write(cached, for: target.key)
                fresh += forecast.activeAlerts(at: date).map { (target.name, target.key, $0) }
            case .failure(let error):
                failures.append(error)
            case nil:
                break
            }
        }
        // The last forecast for here is kept while iOS can't say where that is.
        await cache?.keepOnly(Set(targets.map(\.key)).union(usesLocation ? [ForecastCache.here] : []))
        await announce(fresh, at: date)
        await announceRain(at: date)

        guard !failures.isEmpty else { return missing ? .failed(Self.noLocationLine) : .done }
        if failures.contains(where: { ($0 as? WeatherError) == .offline }) { return .offline }
        return .failed("\(service.source.name) didn't answer. Try again in a minute.")
    }

    /// Takes up a units choice made elsewhere (Account → Units).
    public func reloadUnits() {
        let stored = WeatherUnits.stored(in: defaults)
        if stored != units { units = stored }
    }

    /// The four shared choices, for Weather's Units sheet.
    var appUnits: AppUnits {
        get { AppUnits.stored(in: defaults) }
        set {
            newValue.store(in: defaults)
            reloadUnits()
        }
    }

    func setRainAlerts(_ on: Bool) async {
        guard on else { rainAlertsOn = false; return }
        rainAlertsOn = await notices?.requestPermission() ?? false
        notificationsRefused = !rainAlertsOn
    }

    /// At most one rain notice for a place every three hours, and none in quiet hours.
    private func announceRain(at date: Date) async {
        guard rainAlertsOn, let notices, !alertChoices(date).quietNow else { return }
        var told = defaults.dictionary(forKey: Self.rainToldKey) as? [String: Double] ?? [:]
        for place in shown {
            guard let forecast = forecast(for: place), date.timeIntervalSince(forecast.fetchedAt) < Self.freshFor,
                  forecast.rainStartsSoon(at: date),
                  date.timeIntervalSince1970 - (told[place.key] ?? 0) > 3 * 3600 else { continue }
            let line = NextHour.summary(of: forecast, at: date, units: units).headline
            await notices.notify(title: "Rain soon in \(place.name)", body: line, target: AnnouncedAlerts.target(place: place.key, alertID: AnnouncedAlerts.rainID), quiet: false)
            told[place.key] = date.timeIntervalSince1970
        }
        defaults.set(told, forKey: Self.rainToldKey)
    }

    private func announce(_ alerts: [(place: String, key: String, alert: WeatherAlert)], at date: Date) async {
        guard alertsOn, let notices else { return }
        let choices = alertChoices(date)
        var seen = Set(defaults.stringArray(forKey: AnnouncedAlerts.defaultsKey) ?? [])
        for item in alerts where item.key != ForecastCache.here || usesLocation {
            guard !AnnouncedAlerts.toAnnounce([(item.place, item.alert)], seen: seen, at: date, choices: choices).isEmpty else { continue }
            let mark = AnnouncedAlerts.mark(item.alert.id)
            let target = AnnouncedAlerts.target(place: item.key, alertID: item.alert.id)
            await notices.notify(
                title: "\(item.alert.event) for \(item.place)", body: item.alert.headline, target: target,
                quiet: AnnouncedAlerts.isQuiet(item.alert, by: choices)
            )
            seen.insert(mark)
        }
        defaults.set(Array(seen.sorted().suffix(200)), forKey: AnnouncedAlerts.defaultsKey)
    }

    // MARK: Changing

    /// Asks for the location if it hasn't been asked, then shows the weather where the person is.
    func useAutomaticLocation() async {
        guard !Task.isCancelled, !openedExplicitly, requestedPlace == nil, requestedAlert == nil, shouldAskForLocation else { return }
        await useMyLocation(automatically: true)
    }

    func endPresentation() {
        openedExplicitly = false
    }

    public func useMyLocation() async {
        await useMyLocation(automatically: false)
    }

    private func useMyLocation(automatically: Bool) async {
        defaults.set(true, forKey: Self.askedKey)
        defaults.set(true, forKey: Self.useLocationKey)
        guard let location else { return }
        _ = await location.roughLocation()
        locationAccess = location.access
        if automatically && Task.isCancelled { return }
        if usesLocation && (!automatically || !openedExplicitly) { selected = ForecastCache.here }
        await pull()
    }

    /// Shows only the saved places, without asking iOS to stop.
    public func stopUsingLocation() {
        defaults.set(false, forKey: Self.useLocationKey)
        here = nil
        namedHere = nil
        forecasts[ForecastCache.here] = nil
        locationAccess = location?.access ?? .denied
        if selected == ForecastCache.here { selected = nil }
        calendarForecastRevision = UUID()
        Task { await cache?.keepOnly(Set(places.map(\.id.uuidString))) }
    }

    /// Remembers the location was asked about, when the person says not now.
    public func notNowForLocation() {
        defaults.set(true, forKey: Self.askedKey)
    }

    public func search(_ query: String) async throws -> [WeatherPlace] {
        try await searcher.places(matching: query)
    }

    @discardableResult
    public func add(_ place: WeatherPlace, refresh: Bool = true) async -> Bool {
        let added = placesRecord.add(place, at: now())
        guard await keep() else { return false }
        selected = added.id.uuidString
        if refresh { await pull() }
        return true
    }

    /// A user chose one city from Calendar's Weather place picker. Only that city's coordinates are used.
    public func checkSavedPlace(_ id: UUID) async {
        guard let place = places.first(where: { $0.id == id }), let cache, !Task.isCancelled else { return }
        do {
            var forecast = try await service.forecast(at: place.coordinate)
            guard !Task.isCancelled, self.cache === cache, places.contains(place) else { return }
            if let zone = place.timeZone, TimeZone(identifier: zone) != nil, forecast.source != OpenMeteoSource.sourceName {
                forecast.timeZone = zone
            }
            let value = CachedForecast(name: place.name, forecast: forecast, coordinate: place.coordinate.rough)
            try await cache.write(value, for: id.uuidString)
            guard self.cache === cache, places.contains(place) else { return }
            forecasts[id.uuidString] = value
            calendarForecastRevision = UUID()
        } catch {
            if !Task.isCancelled, self.cache === cache { notice = "Couldn’t check weather for \(place.name). Try again." }
        }
    }

    public func remove(_ id: UUID) async {
        placesRecord.remove(id, at: now())
        _ = await keep()
        forecasts[id.uuidString] = nil
        if selected == id.uuidString { selected = nil }
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) async {
        var ids = places.map(\.id)
        let moving = source.sorted().map { ids[$0] }
        let before = ids[..<min(destination, ids.count)].filter { !moving.contains($0) }
        ids = Array(before) + moving + ids.filter { !moving.contains($0) && !before.contains($0) }
        placesRecord.reorder(ids, at: now())
        _ = await keep()
    }

    private func keep() async -> Bool {
        guard let book else { return false }
        do {
            placesRecord = try await book.add(placesRecord)
            places = placesRecord.places
            calendarForecastRevision = UUID()
            return true
        } catch {
            places = placesRecord.places
            return false
        }
    }

    /// Turns alerts on, asking iOS first. Stays off if notifications aren't allowed.
    public func setAlerts(_ on: Bool) async {
        guard on else {
            alertsOn = false
            return
        }
        alertsOn = await notices?.requestPermission() ?? false
        notificationsRefused = !alertsOn
    }

    /// Opens a place asked for from search.
    public func openRequested() {
        guard phase == .ready, let requestedPlace else { return }
        self.requestedPlace = nil
        openedExplicitly = true
        if places.contains(where: { $0.id == requestedPlace }) {
            selected = requestedPlace.uuidString
        } else {
            notice = "This place is no longer saved."
        }
    }

    func takeRequestedAlert() -> WeatherAlert? {
        guard phase == .ready, let request = requestedAlert else { return nil }
        openedExplicitly = true
        let parts = request.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, shown.contains(where: { $0.key == parts[0] }),
              let alert = forecasts[parts[0]]?.forecast.activeAlerts(at: now())
                .first(where: { AnnouncedAlerts.mark($0.id) == parts[1] }) else {
            // Retain across cache misses until a fresh forecast confirms whether the alert ended (cause 3).
            return nil
        }
        requestedAlert = nil
        selected = parts[0]
        return alert
    }

    public func dismissRequestedAlert() {
        requestedAlert = nil
    }
}
