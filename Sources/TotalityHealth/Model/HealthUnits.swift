import Foundation

/// kg or lb, kcal or kJ, and cm or in (issue 304, answer 4). They start from the iPhone's region and can be
/// changed in Health's settings. The choice stays on this iPhone: it says nothing about the person.
public struct HealthUnits: Codable, Equatable, Sendable {
    public enum Mass: String, Codable, Sendable, CaseIterable, Identifiable {
        case kg, lb
        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    public enum Energy: String, Codable, Sendable, CaseIterable, Identifiable {
        case kcal, kJ
        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    public enum Length: String, Codable, Sendable, CaseIterable, Identifiable {
        case cm, inch = "in"
        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    public var mass: Mass
    public var energy: Energy
    public var length: Length

    public init(mass: Mass, energy: Energy, length: Length) {
        self.mass = mass
        self.energy = energy
        self.length = length
    }

    /// The region's own: the US uses lb and inches, the UK kg and cm, Australia and New Zealand kJ, and
    /// everywhere else kg, cm and kcal.
    public init(locale: Locale) {
        let region = locale.region?.identifier ?? ""
        let energy: Energy = ["AU", "NZ"].contains(region) ? .kJ : .kcal
        switch locale.measurementSystem {
        case .us: self.init(mass: .lb, energy: energy, length: .inch)
        default: self.init(mass: .kg, energy: energy, length: .cm)
        }
    }

    public static let defaultsKey = "health.units"

    public static func stored(in defaults: UserDefaults, locale: Locale = .autoupdatingCurrent) -> HealthUnits {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(HealthUnits.self, from: $0) } ?? HealthUnits(locale: locale)
    }

    public func store(in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    // MARK: Converting. Everything is kept in kg, kcal and cm; these are only for showing and typing.

    static let poundsPerKilogram = 2.204_622_621_8
    static let kilojoulesPerKilocalorie = 4.184

    /// A body weight in the chosen unit, to one decimal place.
    public func massValue(_ kilograms: Double) -> Double {
        let value = mass == .lb ? kilograms * Self.poundsPerKilogram : kilograms
        return (value * 10).rounded() / 10
    }

    public func kilograms(from value: Double) -> Double {
        mass == .lb ? value / Self.poundsPerKilogram : value
    }

    /// Such as "80.7 kg" or "177.9 lb".
    public func weight(_ kilograms: Double) -> String {
        "\(massValue(kilograms).formatted(.number.precision(.fractionLength(0...1)))) \(mass.symbol)"
    }

    /// A weight to the nearest whole unit, for estimates and totals.
    public func wholeWeight(_ kilograms: Double) -> String {
        "\(massValue(kilograms).formatted(.number.precision(.fractionLength(0)))) \(mass.symbol)"
    }

    /// An energy amount in the chosen unit, whole.
    public func energyValue(_ kilocalories: Double) -> Int {
        Int((energy == .kJ ? kilocalories * Self.kilojoulesPerKilocalorie : kilocalories).rounded())
    }

    public func kilocalories(from value: Double) -> Double {
        energy == .kJ ? value / Self.kilojoulesPerKilocalorie : value
    }

    /// Such as "2,450 kcal".
    public func energyText(_ kilocalories: Double) -> String {
        "\(energyValue(kilocalories).formatted()) \(energy.symbol)"
    }

    public func lengthValue(_ centimetres: Double) -> Double {
        let value = length == .inch ? centimetres / 2.54 : centimetres
        return (value * 10).rounded() / 10
    }

    public func centimetres(from value: Double) -> Double {
        length == .inch ? value * 2.54 : value
    }

    /// Such as "178 cm" or "5 ft 10 in".
    public func height(_ centimetres: Double) -> String {
        guard length == .inch else { return "\(Int(centimetres.rounded())) cm" }
        let inches = Int((centimetres / 2.54).rounded())
        return "\(inches / 12) ft \(inches % 12) in"
    }

    /// The summary line in settings, such as "kg, cm, kcal".
    public var summary: String { "\(mass.symbol), \(length.symbol), \(energy.symbol)" }
}
