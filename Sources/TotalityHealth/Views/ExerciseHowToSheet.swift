import SwiftUI
import TotalityUI

/// How to do one exercise: its steps and the muscles it works. All of it is in the app, so it opens offline.
struct ExerciseHowToSheet: View {
    let exercise: Exercise
    let onClose: () -> Void

    private var isLong: Bool { exercise.shortName.count > 22 }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if isLong {
                        // A long name wraps here; the header has room for one line.
                        Text(exercise.shortName)
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: Space.s3) {
                        if exercise.steps.isEmpty {
                            HealthNote("No steps for this one")
                        }
                        ForEach(Array(exercise.steps.enumerated()), id: \.offset) { index, step in
                            Text("\(index + 1). \(step)")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .itemCard()
                    SideBySide(alignment: .center, spacing: Space.s3) {
                        Text("Works")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: Space.s2) {
                            ForEach(exercise.works) { muscle in MuscleDot(muscle: muscle) }
                            Text(exercise.worksText)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .itemCard()
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(isLong ? "How to" : exercise.shortName, onClose: onClose)
        }
    }
}

/// A muscle group's color.
struct MuscleDot: View {
    let muscle: Exercise.Muscle

    var body: some View {
        Circle()
            .fill(muscle.color.color)
            .frame(width: Space.s2, height: Space.s2)
            .accessibilityHidden(true)
    }
}

extension Exercise {
    /// The main muscle and then the others, each once.
    var works: [Muscle] { [muscle] + secondary.filter { $0 != muscle } }
    var worksText: String {
        let names = works.map(\.name)
        return ([names[0]] + names.dropFirst().map { $0.lowercased() }).joined(separator: ", ")
    }
}

extension Exercise.Muscle {
    var color: ColorToken {
        let theme = Theme.current
        return switch self {
        case .chest: theme.clay
        case .lats, .middleBack, .lowerBack, .traps: theme.teal
        case .shoulders, .neck: theme.gold
        case .biceps, .triceps, .forearms: theme.plum
        case .quadriceps, .hamstrings, .glutes, .adductors, .abductors, .calves: theme.pine
        case .abdominals: theme.blue
        }
    }
}
