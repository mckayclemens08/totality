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
    /// Shows iOS's sheet for saving workouts and food to Apple Health (issue 304, answer 3).
    func requestWriteAccess() async throws
    /// Reading and saving together, in one sheet.
    func requestAccess(_ kinds: Set<HealthReadKind>, saving: Bool) async throws
    /// Saves a finished workout. The same `syncID` at a higher version replaces the earlier copy.
    func save(_ workout: HealthWorkoutRecord) async throws
    /// Saves what one diary entry holds, as energy and macro samples tagged with the entry's ID.
    func saveFood(_ id: UUID, nutrients: Nutrients, at date: Date, version: Int) async throws
    /// Takes one diary entry's samples back out.
    func deleteFood(_ id: UUID) async throws
    /// Weigh-ins since `start`, oldest first, for Progress.
    func weights(since start: Date) async throws -> [WeighIn]
}

extension HealthReading {
    /// Reading and saving in one iOS sheet. Two sheets back to back could leave the first one's
    /// "Opening Apple Health…" stuck (walkthrough 2026-12-13).
    public func requestAccess(_ kinds: Set<HealthReadKind>, saving: Bool) async throws {
        try await requestAccess(kinds)
        if saving { try await requestWriteAccess() }
    }

    public func requestWriteAccess() async throws {}
    public func save(_ workout: HealthWorkoutRecord) async throws {}
    public func saveFood(_ id: UUID, nutrients: Nutrients, at date: Date, version: Int) async throws {}
    public func deleteFood(_ id: UUID) async throws {}
    public func weights(since start: Date) async throws -> [WeighIn] { [] }
}

/// A workout as Apple Health gets it: when, what kind and how far. Never the sets.
public struct HealthWorkoutRecord: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case strength, hiking }
    public var syncID: String
    public var kind: Kind
    public var start: Date
    public var end: Date
    public var metres: Double
    public var version: Int

    public init(syncID: String, kind: Kind, start: Date, end: Date, metres: Double = 0, version: Int = 1) {
        self.syncID = syncID
        self.kind = kind
        self.start = start
        self.end = end
        self.metres = metres
        self.version = version
    }
}

public struct WeighIn: Equatable, Sendable, Identifiable {
    public var date: Date
    public var kilograms: Double
    public var id: Date { date }

    public init(date: Date, kilograms: Double) {
        self.date = date
        self.kilograms = kilograms
    }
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

    // MARK: Saving (issue 304, answer 3)

    static var foodTypes: [(HKQuantityTypeIdentifier, HKUnit, KeyPath<Nutrients, Double>)] {
        [
            (.dietaryEnergyConsumed, .kilocalorie(), \.kilocalories),
            (.dietaryProtein, .gram(), \.protein),
            (.dietaryCarbohydrates, .gram(), \.carbs),
            (.dietaryFatTotal, .gram(), \.fat),
        ]
    }

    static var writeTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [HKObjectType.workoutType(), HKQuantityType(.distanceWalkingRunning)]
        for (id, _, _) in foodTypes { types.insert(HKQuantityType(id)) }
        return types
    }

    public func requestAccess(_ kinds: Set<HealthReadKind>, saving: Bool) async throws {
        guard isAvailable else { throw HealthError.unavailable }
        guard !kinds.isEmpty || saving else { return }
        do {
            try await store.requestAuthorization(toShare: saving ? Self.writeTypes : [],
                                                 read: Set(kinds.map(Self.objectType)))
        } catch {
            throw HealthError.failed
        }
    }

    public func requestWriteAccess() async throws {
        guard isAvailable else { throw HealthError.unavailable }
        do {
            try await store.requestAuthorization(toShare: Self.writeTypes, read: [])
        } catch {
            throw HealthError.failed
        }
    }

    public func save(_ workout: HealthWorkoutRecord) async throws {
        guard isAvailable else { throw HealthError.unavailable }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = workout.kind == .hiking ? .hiking : .traditionalStrengthTraining
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        do {
            try await builder.beginCollection(at: workout.start)
            if workout.metres > 0 {
                let distance = HKQuantitySample(
                    type: HKQuantityType(.distanceWalkingRunning), quantity: HKQuantity(unit: .meter(), doubleValue: workout.metres),
                    start: workout.start, end: workout.end
                )
                try await builder.addSamples([distance])
            }
            try await builder.addMetadata([HKMetadataKeySyncIdentifier: workout.syncID, HKMetadataKeySyncVersion: workout.version])
            try await builder.endCollection(at: workout.end)
            _ = try await builder.finishWorkout()
        } catch {
            throw HealthError.failed
        }
    }

    public func saveFood(_ id: UUID, nutrients: Nutrients, at date: Date, version: Int) async throws {
        guard isAvailable else { throw HealthError.unavailable }
        let samples = Self.foodTypes.compactMap { type, unit, path -> HKQuantitySample? in
            let value = nutrients[keyPath: path]
            guard value > 0 else { return nil }
            return HKQuantitySample(
                type: HKQuantityType(type), quantity: HKQuantity(unit: unit, doubleValue: value), start: date, end: date,
                metadata: [HKMetadataKeySyncIdentifier: Self.foodSyncID(id, type), HKMetadataKeySyncVersion: version]
            )
        }
        // A number edited down to nothing takes its earlier sample with it.
        for (type, _, path) in Self.foodTypes where nutrients[keyPath: path] <= 0 {
            let old = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [Self.foodSyncID(id, type)])
            _ = try? await store.deleteObjects(of: HKQuantityType(type), predicate: old)
        }
        guard !samples.isEmpty else { return }
        do {
            try await store.save(samples)
        } catch {
            throw HealthError.failed
        }
    }

    public func deleteFood(_ id: UUID) async throws {
        guard isAvailable else { throw HealthError.unavailable }
        for (type, _, _) in Self.foodTypes {
            let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [Self.foodSyncID(id, type)])
            do {
                _ = try await store.deleteObjects(of: HKQuantityType(type), predicate: predicate)
            } catch let error as HKError where error.code == .errorNoData {
                continue
            } catch {
                throw HealthError.failed
            }
        }
    }

    static func foodSyncID(_ id: UUID, _ type: HKQuantityTypeIdentifier) -> String {
        "totality.food.\(id.uuidString.lowercased()).\(type.rawValue)"
    }

    public func weights(since start: Date) async throws -> [WeighIn] {
        guard isAvailable else { throw HealthError.unavailable }
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: HKQuery.predicateForSamples(withStart: start, end: nil))],
            sortDescriptors: [SortDescriptor(\.endDate)]
        )
        let samples = (try? await query.result(for: store)) ?? []
        return samples.map { WeighIn(date: $0.endDate, kilograms: $0.quantity.doubleValue(for: .gramUnit(with: .kilo))) }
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
