import Foundation
import os

/// Measures launch and module-open intervals (tap to usable) with `OSSignposter` (Ruling A2).
/// Target: usable within a third of a second (333 ms) of the tap from saved content.
/// Holds only module identifiers and durations — never user content.
public final class AppTiming: @unchecked Sendable {
    public static let shared = AppTiming()
    public static let targetMilliseconds: Double = 333

    public struct Measurement: Equatable, Sendable {
        public let name: String
        public let milliseconds: Double
        public var meetsTarget: Bool { milliseconds <= AppTiming.targetMilliseconds }

        public init(name: String, milliseconds: Double) {
            self.name = name
            self.milliseconds = milliseconds
        }
    }

    private let signposter: OSSignposter
    private let lock = NSLock()
    private var openStarts: [String: (start: ContinuousClock.Instant, state: OSSignpostIntervalState)] = [:]
    private var recorded: [Measurement] = []
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let maxRecorded: Int

    public init(
        subsystem: String = "app.totality",
        category: String = "Open",
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        maxRecorded: Int = 200
    ) {
        self.signposter = OSSignposter(subsystem: subsystem, category: category)
        self.clock = clock
        self.maxRecorded = maxRecorded
    }

    /// Marks the moment the person tapped a module tile or started launch.
    public func begin(_ name: String) {
        let state = signposter.beginInterval("Open", "\(name, privacy: .public)")
        let now = clock()
        lock.withLock {
            openStarts[name] = (now, state)
        }
    }

    /// Convenience for a module tile tap.
    public func begin(module: ModuleID) {
        begin("module.\(module.rawValue)")
    }

    /// Marks the moment usable content is on screen and returns the elapsed measurement, if started.
    @discardableResult
    public func end(_ name: String) -> Measurement? {
        let entry = lock.withLock { openStarts.removeValue(forKey: name) }
        guard let entry else { return nil }
        signposter.endInterval("Open", entry.state, "\(name, privacy: .public)")
        let elapsed = entry.start.duration(to: clock()).components
        let ms = Double(elapsed.seconds) * 1000.0 + Double(elapsed.attoseconds) / 1_000_000_000_000_000.0
        let measurement = Measurement(name: name, milliseconds: max(0, ms))
        lock.withLock {
            recorded.append(measurement)
            if recorded.count > maxRecorded {
                recorded.removeFirst(recorded.count - maxRecorded)
            }
        }
        return measurement
    }

    @discardableResult
    public func end(module: ModuleID) -> Measurement? {
        end("module.\(module.rawValue)")
    }

    /// Cancels an in-flight interval without recording it (e.g., cancelled navigation).
    public func cancel(_ name: String) {
        let entry = lock.withLock { openStarts.removeValue(forKey: name) }
        guard let entry else { return }
        signposter.endInterval("Open", entry.state, "cancelled")
    }

    /// Recent measurements, oldest first.
    public var measurements: [Measurement] {
        lock.withLock { recorded }
    }

    /// Latest measurement for a given name.
    public func latest(_ name: String) -> Measurement? {
        lock.withLock { recorded.last { $0.name == name } }
    }

    public func latest(module: ModuleID) -> Measurement? {
        latest("module.\(module.rawValue)")
    }

    public func reset() {
        lock.withLock {
            openStarts.removeAll()
            recorded.removeAll()
        }
    }
}
