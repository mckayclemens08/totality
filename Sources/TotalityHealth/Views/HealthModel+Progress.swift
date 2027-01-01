import Foundation

/// Progress (issue 304, screen 6) and the export in settings.
extension HealthModel {
    public enum Span: String, CaseIterable, Identifiable {
        case month = "1M", quarter = "3M", year = "1Y"
        public var id: String { rawValue }
        var months: Int {
            switch self {
            case .month: 1
            case .quarter: 3
            case .year: 12
            }
        }
    }

    public func weighIns(in span: Span) -> [WeighIn] {
        let start = Calendar.current.date(byAdding: .month, value: -span.months, to: now()) ?? now()
        return weighIns.filter { $0.date >= start }
    }

    /// Kilograms lifted in each of the last `weeks` weeks, oldest first, with each week's start.
    public func weeklyVolume(weeks: Int = 6) -> [(week: Date, kilograms: Double)] {
        let calendar = Calendar.current
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now())?.start else { return [] }
        return (0..<weeks).reversed().compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            let total = finishedWorkouts.filter { $0.startedAt >= start && $0.startedAt < end }.reduce(0) { $0 + $1.volume }
            return (start, total)
        }
    }

    /// Where the weekly bars start, so weeks that differ look different: a round number under the lightest
    /// week, or zero with fewer than two weeks to compare. The chart says when it isn't zero.
    static func chartBase(_ values: [Double]) -> Double {
        let lifted = values.filter { $0 > 0 }
        guard lifted.count > 1, let least = lifted.min(), let most = lifted.max(), least > most / 2 else { return 0 }
        let step = pow(10, floor(log10(most)) - 1)
        return max(0, floor((least - (most - least) / 2) / step) * step)
    }

    /// Each exercise's best estimated one-rep max and when, best first.
    public var bestLifts: [(exerciseID: String, estimatedMax: Double, date: Date)] {
        var best: [String: (Double, Date)] = [:]
        for workout in finishedWorkouts {
            for entry in workout.entries {
                for set in entry.doneSets where set.kilograms > 0 && set.estimatedMax > (best[entry.exerciseID]?.0 ?? 0) {
                    best[entry.exerciseID] = (set.estimatedMax, workout.startedAt)
                }
            }
        }
        return best.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.estimatedMax > $1.estimatedMax }
    }

    // MARK: Export

    /// The food diary and workouts as two CSV files, in the chosen units, for the person to save or send.
    public func export() -> [(name: String, text: String)] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let time = ISO8601DateFormatter()
        var food = ["date,meal,food,brand,amount,grams,\(units.energy.symbol),protein_g,carbs_g,fat_g"]
        for key in contents.days.keys.sorted() {
            guard let diary = contents.days[key] else { continue }
            for entry in diary.entries.sorted(by: { $0.loggedAt < $1.loggedAt }) {
                let n = entry.nutrients
                food.append([
                    key, entry.meal.rawValue, entry.food.name, entry.food.brand ?? "", entry.amountText, FoodText.number(entry.grams),
                    "\(units.energyValue(n.kilocalories))", FoodText.number(n.protein), FoodText.number(n.carbs), FoodText.number(n.fat),
                ].map(Self.csv).joined(separator: ","))
            }
        }
        var lifts = ["date,started,ended,workout,exercise,set,\(units.mass.symbol),reps"]
        for workout in finishedWorkouts.reversed() {
            for entry in workout.entries {
                for (index, set) in entry.doneSets.enumerated() {
                    lifts.append([
                        day.string(from: workout.startedAt), time.string(from: workout.startedAt), workout.endedAt.map(time.string) ?? "",
                        workout.title, exerciseName(entry.exerciseID), "\(index + 1)",
                        FoodText.number(units.massValue(set.kilograms)), "\(set.reps)",
                    ].map(Self.csv).joined(separator: ","))
                }
            }
        }
        return [("Health food diary.csv", food.joined(separator: "\n") + "\n"), ("Health workouts.csv", lifts.joined(separator: "\n") + "\n")]
    }

    /// One CSV field. A leading =, +, - or @ is quoted with an apostrophe so a spreadsheet won't run it.
    static func csv(_ field: String) -> String {
        var value = field
        if let first = value.first, "=+-@".contains(first), Double(value) == nil { value = "'" + value }
        guard value.contains(where: { ",\"\n\r".contains($0) }) || value != field else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
