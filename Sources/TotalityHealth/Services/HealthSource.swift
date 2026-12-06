import Foundation

/// Where Health's daily numbers come from: Apple Health on an iPhone, a fake in tests.
public protocol HealthReading: Sendable {
    /// Whether this device has Apple Health at all (an iPad or Mac may not).
    var isAvailable: Bool { get }
    /// Shows iOS's own sheet for the chosen types. iOS never says what was allowed: a type turned down
    /// simply reads as empty.
    func requestAccess(_ kinds: Set<HealthReadKind>) async throws
    /// Today's numbers, as of `now`.
    func day(_ now: Date) async throws -> HealthDay
}

#if canImport(HealthKit)
import HealthKit

/// Apple Health, read on this iPhone (issue 304). Nothing it returns leaves the device.
public final class HealthKitSource: HealthReading, @unchecked Sendable {
    private let store = HKHealthStore()

    public init() {}

    public var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    static func objectType(_ kind: HealthReadKind) -> HKObjectType {
        switch kind {
        case .steps: HKQuantityType(.stepCount)
        case .activeEnergy: HKQuantityType(.activeEnergyBurned)
        case .sleep: HKCategoryType(.sleepAnalysis)
        case .restingHeartRate: HKQuantityType(.restingHeartRate)
        case .bodyWeight: HKQuantityType(.bodyMass)
        }
    }

    public func requestAccess(_ kinds: Set<HealthReadKind>) async throws {
        guard isAvailable else { throw HealthError.unavailable }
        guard !kinds.isEmpty else { return }
        do {
            try await store.requestAuthorization(toShare: [], read: Set(kinds.map(Self.objectType)))
        } catch {
            throw HealthError.failed
        }
    }

    public func day(_ now: Date) async throws -> HealthDay {
        guard isAvailable else { throw HealthError.unavailable }
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: now)
        async let steps = sum(.stepCount, unit: .count(), from: midnight, to: now)
        async let active = sum(.activeEnergyBurned, unit: .kilocalorie(), from: midnight, to: now)
        async let activeLast = latest(.activeEnergyBurned, since: midnight)
        async let sleep = lastNight(now: now)
        async let resting = latest(.restingHeartRate, since: calendar.date(byAdding: .day, value: -1, to: now) ?? midnight)
        async let restingAverage = average(.restingHeartRate, unit: .count().unitDivided(by: .minute()),
                                           from: calendar.date(byAdding: .day, value: -3, to: midnight) ?? midnight, to: now)
        async let weight = latest(.bodyMass, since: calendar.date(byAdding: .day, value: -90, to: now) ?? midnight)
        let restingSample = await resting
        let weightSample = await weight
        return HealthDay(
            date: now,
            steps: await steps.map { Int($0.rounded()) },
            activeKilocalories: await active,
            activeAsOf: await activeLast?.endDate,
            sleep: await sleep,
            restingHeartRate: restingSample.map { Int($0.quantity.doubleValue(for: .count().unitDivided(by: .minute())).rounded()) },
            restingAverage: await restingAverage.map { Int($0.rounded()) },
            kilograms: weightSample.map { $0.quantity.doubleValue(for: .gramUnit(with: .kilo)) },
            weighedAt: weightSample?.endDate
        )
    }

    private func sum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, from start: Date, to end: Date) async -> Double? {
        let predicate = HKSamplePredicate.quantitySample(
            type: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: start, end: end)
        )
        let query = HKStatisticsQueryDescriptor(predicate: predicate, options: .cumulativeSum)
        return try? await query.result(for: store)?.sumQuantity()?.doubleValue(for: unit)
    }

    private func average(_ id: HKQuantityTypeIdentifier, unit: HKUnit, from start: Date, to end: Date) async -> Double? {
        let predicate = HKSamplePredicate.quantitySample(
            type: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: start, end: end)
        )
        let query = HKStatisticsQueryDescriptor(predicate: predicate, options: .discreteAverage)
        return try? await query.result(for: store)?.averageQuantity()?.doubleValue(for: unit)
    }

    private func latest(_ id: HKQuantityTypeIdentifier, since start: Date) async -> HKQuantitySample? {
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: start, end: nil))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1
        )
        return try? await query.result(for: store).first
    }

    /// The sleep that ended since 6 pm yesterday: time asleep in any stage, from first falling asleep to
    /// last waking.
    private func lastNight(now: Date) async -> HealthSleep? {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .hour, value: -6, to: calendar.startOfDay(for: now)) ?? now
        let query = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: start, end: now))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        guard let samples = try? await query.result(for: store) else { return nil }
        let asleepValues = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
        let asleep = samples.filter { asleepValues.contains($0.value) }
        guard let first = asleep.first, let last = asleep.map(\.endDate).max() else { return nil }
        return HealthSleep(asleep: HealthSleep.covered(asleep.map { ($0.startDate, $0.endDate) }), start: first.startDate, end: last)
    }
}
#endif
