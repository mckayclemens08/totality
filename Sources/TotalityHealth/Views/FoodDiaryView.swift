import SwiftUI
import TotalityCore
import TotalityUI

/// The food diary (mockup screen 4a): a day's four meals with their items and totals. Arrows move by day.
struct FoodDiaryView: View {
    @Bindable var model: HealthModel
    var onAdd: (Meal) -> Void = { _ in }
    @State private var editing: FoodEntry?
    @State private var pendingRemoval: (entry: FoodEntry, date: Date)?

    var body: some View {
        let theme = Theme.current
        let day = model.foodDay(for: model.foodDate)
        let total = day.total
        let units = model.units
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s2) {
                HeaderButton("Day before", systemImage: "chevron.left") { move(by: -1) }
                Spacer()
                VStack(spacing: Space.s1 / 2) {
                    Text(dayTitle)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    if total.kilocalories > 0 {
                        Text(summary(total))
                            .font(Typeface.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.center)
                    }
                }
                Spacer()
                HeaderButton("Day after", systemImage: "chevron.right") { move(by: 1) }
                    .opacity(isToday ? 0.35 : 1)
                    .disabled(isToday)
            }
            .itemCard()
            ForEach(Meal.allCases) { meal in
                mealSection(meal, entries: day.entries(in: meal))
            }
        }
        .sheet(item: $editing) { entry in
            NavigationStack {
                ServingPicker(model: model, food: entry.food, meal: entry.meal, existing: entry, date: model.foodDate) { editing = nil }
            }
        }
        .confirmsPermanentDelete($pendingRemoval, title: { "Delete the food entry for “\($0.entry.food.name)”?" }) { removal in
            Task { await model.removeFood(removal.entry, on: removal.date) }
        }
    }

    private func summary(_ total: Nutrients) -> String {
        let units = model.units
        let left = max(model.goals.kilocalories - total.kilocalories, 0)
        return "\(units.energyText(total.kilocalories)) · \(units.energyValue(left).formatted()) left · \(Int(total.protein.rounded())) g protein"
    }

    private var isToday: Bool { Calendar.current.isDateInToday(model.foodDate) }

    private var dayTitle: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(model.foodDate) { return "Today" }
        if calendar.isDateInYesterday(model.foodDate) { return "Yesterday" }
        return model.foodDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    private func move(by days: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: days, to: model.foodDate),
              next <= Date() || Calendar.current.isDateInToday(next) else { return }
        withMotion(Motion.snappy) { model.foodDate = next }
    }

    private func mealSection(_ meal: Meal, entries: [FoodEntry]) -> some View {
        let energy = entries.reduce(0) { $0 + $1.nutrients.kilocalories }
        return VStack(alignment: .leading, spacing: Space.s2) {
            SideBySide(alignment: .center, spacing: Space.s2) {
                SectionLabel(entries.isEmpty ? meal.name : "\(meal.name) · \(model.units.energyText(energy))")
                // The buttons keep their words on one line; the heading beside them gives way.
                HStack(spacing: Space.s4) {
                    if !model.yesterdayEntries(meal, before: model.foodDate).isEmpty {
                        action("Same as yesterday") {
                            let date = model.foodDate
                            Task { await model.copyYesterday(meal, on: date) }
                        }
                    }
                    action("Add") { onAdd(meal) }
                        .accessibilityLabel("Add to \(meal.name)")
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            if !entries.isEmpty {
                GlassGroup {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().overlay(Theme.current.highlight.color) }
                        Button { editing = entry } label: { row(entry).padding(.vertical, Space.s3) }
                            .buttonStyle(SoftPress())
                            .contextMenu {
                                Button("Delete permanently", systemImage: "trash", role: .destructive) {
                                    pendingRemoval = (entry, model.foodDate)
                                }
                            }
                    }
                }
            }
        }
    }

    private func action(_ title: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(Theme.current.textPrimary.color)
                .touchTarget()
        }
        .buttonStyle(TextPress())
    }

    private func row(_ entry: FoodEntry) -> some View {
        let theme = Theme.current
        let n = entry.nutrients
        var detail = entry.amountText
        if n.protein >= 1 { detail += " · \(Int(n.protein.rounded())) g protein" }
        return HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(entry.food.name)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            Text(model.units.energyValue(n.kilocalories).formatted())
                .font(Typeface.body)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
        }
        .contentShape(Rectangle())
    }
}
