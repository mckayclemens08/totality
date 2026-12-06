import Foundation
import Observation
import TotalityCore

/// What was eaten today. Zero until the food diary lands (issue 304, PR 3), which fills it in.
public struct HealthIntake: Equatable, Sendable {
    public var kilocalories: Double
    public var protein: Double
    public var carbs: Double
    public var fat: Double

    public init(kilocalories: Double = 0, protein: Double = 0, carbs: Double = 0, fat: Double = 0) {
        self.kilocalories = kilocalories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
    }
}

/// Health's screens and tiles (issue 304): goals sealed on this iPhone, and today's numbers read live from
/// Apple Health. Apple Health's own data is never kept or uploaded.
@MainActor
@Observable
public final class HealthModel {
    public enum Phase: Equatable { case loading, ready, failed }
    public enum Reading: Equatable { case idle, loading, loaded, failed }

    public private(set) var phase = Phase.loading
    public private(set) var settings = HealthSettings()
    public private(set) var day: HealthDay?
    public private(set) var reading = Reading.idle
    public private(set) var intake = HealthIntake()
    /// Whether the person has been through iOS's Apple Health sheet here. iOS never says which types were
    /// allowed, so this is the most Health can know.
    public private(set) var connected: Bool
    /// The types the person chose last time, so the sheet opens as they left it.
    public private(set) var chosen: Set<HealthReadKind>
    /// A short line about something that went wrong, shown once.
    public var notice: String?

    public var units: HealthUnits {
        didSet { if units != oldValue { units.store(in: defaults) } }
    }

    private let book: HealthBook?
    private let source: (any HealthReading)?
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date

    static let connectedKey = "health.connected"
    static let chosenKey = "health.read"

    public init(
        book: HealthBook?, source: (any HealthReading)?, defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.book = book
        self.source = source
        self.defaults = defaults
        self.now = now
        units = HealthUnits.stored(in: defaults)
        connected = defaults.bool(forKey: Self.connectedKey)
        let saved = (defaults.stringArray(forKey: Self.chosenKey) ?? []).compactMap(HealthReadKind.init(rawValue:))
        chosen = saved.isEmpty ? Set(HealthReadKind.allCases) : Set(saved)
    }

    /// Whether this device has Apple Health at all.
    public var isAvailable: Bool { source?.isAvailable ?? false }

    public func load() async {
        guard let book else {
            phase = .failed
            return
        }
        settings = await book.load()
        phase = .ready
        await refresh()
    }

    /// Reads today again from Apple Health. Quiet: a failure leaves the last numbers and says so in place.
    public func refresh() async {
        guard connected, let source, source.isAvailable else { return }
        reading = .loading
        do {
            day = try await source.day(now())
            reading = .loaded
        } catch {
            reading = .failed
        }
    }

    /// Shows iOS's sheet for the chosen types, then reads today.
    public func connect(_ kinds: Set<HealthReadKind>) async {
        guard let source, source.isAvailable else {
            notice = "Apple Health isn't on this device."
            return
        }
        do {
            try await source.requestAccess(kinds)
            chosen = kinds
            defaults.set(kinds.map(\.rawValue).sorted(), forKey: Self.chosenKey)
            connected = true
            defaults.set(true, forKey: Self.connectedKey)
            await refresh()
        } catch {
            notice = "Apple Health didn't open. Try again."
        }
    }

    // MARK: Goals

    /// Saves goals set by hand or by the calculator, with the details the calculator used, if any.
    public func setGoals(_ goals: HealthGoals, body: BodyDetails? = nil) async {
        var next = settings
        next.goals = goals.clamped
        next.goalsSet = true
        if let body { next.body = body }
        do {
            try await book?.save(next)
            settings = next
        } catch {
            notice = "Your goals couldn't be saved. Try again."
        }
    }

    public var goals: HealthGoals { settings.goals }

    /// Energy left today against the goal; below zero when over.
    public var kilocaloriesLeft: Double { goals.kilocalories - intake.kilocalories }

    // MARK: Home

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        if let steps = day?.steps {
            var lines = ["\(steps.formatted()) steps"]
            if let sleep = day?.sleep { lines.append("\(HealthClock.duration(sleep.asleep)) asleep") }
            return ModuleGlance(lines: lines)
        }
        return ModuleGlance(lines: [connected ? "No steps yet today" : "Connect Apple Health"], isQuiet: true)
    }

    public func stopForKeyChange() async {
        await book?.close()
    }
}
