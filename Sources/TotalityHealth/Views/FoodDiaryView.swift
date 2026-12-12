import SwiftUI
import TotalityCore
import TotalityUI

/// The food diary (mockup screen 4a): a day's four meals with their items and totals. Arrows move by day.
struct FoodDiaryView: View {
    @Bindable var model: HealthModel
    @State private var adding: Meal?
    @State private var editing: FoodEntry?
    @State private var pendingRemoval: (entry: FoodEntry, date: Date)?

    var body: some View {
        let theme = Theme.current
        let day = model.foodDay(for: model.foodDate)
        let total = day.total
        let units = model.units
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                HeaderButton("Day before", systemImage: "chevron.left") { move(by: -1) }
                Spacer()
                Text(dayTitle)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                HeaderButton("Day after", systemImage: "chevron.right") { move(by: 1) }
                    .opacity(isToday ? 0.35 : 1)
                    .disabled(isToday)
            }
            HStack(spacing: Space.s3) {
                HealthFigure(value: units.energyValue(total.kilocalories).formatted(), label: "eaten")
                HealthFigure(value: units.energyValue(max(model.goals.kilocalories - total.kilocalories, 0)).formatted(), label: "left")
                HealthFigure(value: "\(Int(total.protein.rounded())) g", label: "protein")
            }
            .itemCard()
            ForEach(Meal.allCases) { meal in
                mealCard(meal, entries: day.entries(in: meal))
            }
            HealthNote("Food data from USDA FoodData Central and Open Food Facts. Searches go through Totality's server, so the databases never see this iPhone.")
        }
        .sheet(item: $adding) { meal in
            AddFoodSheet(model: model, meal: meal, date: model.foodDate) { adding = nil }
        }
        .sheet(item: $editing) { entry in
            NavigationStack {
                ServingPicker(model: model, food: entry.food, meal: entry.meal, existing: entry, date: model.foodDate) { editing = nil }
            }
        }
        .confirmationDialog(
            pendingRemoval.map { "Delete the food entry for “\($0.entry.food.name)”?" } ?? "Delete this food entry?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { removal in
            Button("Delete permanently", role: .destructive) {
                Task { await model.removeFood(removal.entry, on: removal.date) }
            }
            Button("Cancel", role: .cancel) {}
        }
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

    private func mealCard(_ meal: Meal, entries: [FoodEntry]) -> some View {
        let theme = Theme.current
        let units = model.units
        let energy = entries.reduce(0) { $0 + $1.nutrients.kilocalories }
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text(meal.name)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                Text(units.energyText(energy))
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            if entries.isEmpty {
                Text("Nothing yet")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            ForEach(entries) { entry in
                Button { editing = entry } label: { row(entry) }
                    .buttonStyle(SoftPress())
                    .contextMenu {
                        Button("Delete permanently", systemImage: "trash", role: .destructive) {
                            pendingRemoval = (entry, model.foodDate)
                        }
                    }
            }
            Button { adding = meal } label: {
                Label("Add food", systemImage: "plus")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .buttonStyle(SoftPress())
        }
        .itemCard()
    }

    private func row(_ entry: FoodEntry) -> some View {
        let theme = Theme.current
        let n = entry.nutrients
        var detail = entry.amountText
        if n.protein >= 1 { detail += " · \(Int(n.protein.rounded())) g protein" }
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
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

extension Meal {
    var systemImage: String {
        switch self {
        case .breakfast: "sunrise"
        case .lunch: "sun.max"
        case .dinner: "moon"
        case .snacks: "takeoutbag.and.cup.and.straw"
        }
    }
}
