import Foundation

/// One shared Units setting across Weather, Hiking, and Health (Account → Units, settled 2026-12-26).
/// Stored per device in `UserDefaults`; never leaves the phone.
public struct AppUnits: Codable, Equatable, Sendable {
    public enum Distance: String, Codable, Sendable, CaseIterable, Identifiable {
        case miles, kilometers
        public var id: String { rawValue }
        public var title: String { self == .miles ? "Miles" : "Kilometers" }
        public var symbol: String { self == .miles ? "mi" : "km" }
    }

    public enum Temperature: String, Codable, Sendable, CaseIterable, Identifiable {
        case fahrenheit, celsius
        public var id: String { rawValue }
        public var title: String { self == .fahrenheit ? "°F" : "°C" }
        public var symbol: String { title }
    }

    public enum Weight: String, Codable, Sendable, CaseIterable, Identifiable {
        case lb, kg
        public var id: String { rawValue }
        public var title: String { self == .lb ? "Pounds (lb)" : "Kilograms (kg)" }
        public var symbol: String { rawValue }
    }

    public enum Wind: String, Codable, Sendable, CaseIterable, Identifiable {
        case mph, kmh
        public var id: String { rawValue }
        public var title: String { self == .mph ? "mph" : "km/h" }
        public var symbol: String { title }
    }

    public var distance: Distance
    public var temperature: Temperature
    public var weight: Weight
    public var wind: Wind

    public init(distance: Distance, temperature: Temperature, weight: Weight, wind: Wind) {
        self.distance = distance
        self.temperature = temperature
        self.weight = weight
        self.wind = wind
    }

    public init(locale: Locale = .autoupdatingCurrent) {
        let isUS = locale.measurementSystem == .us
        let isUK = locale.measurementSystem == .uk
        let region = locale.region?.identifier ?? ""
        let usesF = isUS || ["LR", "MM", "BS", "BZ", "KY", "PW"].contains(region)
        distance = (isUS || isUK) ? .miles : .kilometers
        temperature = usesF ? .fahrenheit : .celsius
        weight = isUS ? .lb : .kg
        wind = (isUS || isUK) ? .mph : .kmh
    }

    public static let defaultsKey = "app.units"
    public static let weatherDefaultsKey = "weather.units"
    public static let healthDefaultsKey = "health.units"
    public static let changedNotification = Notification.Name("app.totality.unitsChanged")

    public static func stored(in defaults: UserDefaults = .standard, locale: Locale = .autoupdatingCurrent) -> AppUnits {
        var units = defaults.data(forKey: defaultsKey).flatMap {
            try? JSONDecoder().decode(AppUnits.self, from: $0)
        } ?? AppUnits(locale: locale)
        // Existing installations and edits in the individual settings screens use these keys.
        if let data = defaults.data(forKey: weatherDefaultsKey),
           let fields = try? JSONDecoder().decode([String: String].self, from: data) {
            units.temperature = fields["temperature"].flatMap(Temperature.init(rawValue:)) ?? units.temperature
            units.wind = fields["speed"].flatMap(Wind.init(rawValue:)) ?? units.wind
        }
        if let data = defaults.data(forKey: healthDefaultsKey),
           let fields = try? JSONDecoder().decode([String: String].self, from: data) {
            units.weight = fields["mass"].flatMap(Weight.init(rawValue:)) ?? units.weight
        }
        return units
    }

    /// Saves the unified choice and mirrors it into Weather and Health's keys so every module reads the same units.
    public func store(in defaults: UserDefaults = .standard, locale: Locale = .autoupdatingCurrent) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        // Mirror Weather's JSON format (`WeatherUnits`).
        let weatherJSON: [String: String] = [
            "temperature": temperature.rawValue,
            "speed": wind.rawValue,
        ]
        if let data = try? JSONEncoder().encode(weatherJSON) {
            defaults.set(data, forKey: Self.weatherDefaultsKey)
        }
        // Mirror Health's mass + preserve existing energy/length choice when present.
        var energy = ["AU", "NZ"].contains(locale.region?.identifier ?? "") ? "kJ" : "kcal"
        var length = locale.measurementSystem == .us ? "in" : "cm"
        if let existing = defaults.data(forKey: Self.healthDefaultsKey),
           let dict = try? JSONDecoder().decode([String: String].self, from: existing) {
            energy = dict["energy"] ?? energy
            length = dict["length"] ?? length
        }
        let healthJSON: [String: String] = [
            "mass": weight.rawValue,
            "energy": energy,
            "length": length,
        ]
        if let data = try? JSONEncoder().encode(healthJSON) {
            defaults.set(data, forKey: Self.healthDefaultsKey)
        }
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    /// Compact Account summary, e.g. "Miles, °F".
    public var summary: String {
        "\(distance.title), \(temperature.symbol)"
    }

    /// Full summary line, e.g. "Miles, °F, lb, mph".
    public var fullSummary: String {
        "\(distance.title), \(temperature.symbol), \(weight.symbol), \(wind.symbol)"
    }
}
