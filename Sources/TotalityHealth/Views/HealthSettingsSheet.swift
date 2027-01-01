import SwiftUI
import TotalityCore
import TotalityUI

/// Goals (mockup "goals"): set by hand, or worked out with the sum shown.
struct HealthGoalsSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case hand, work
        var id: String { rawValue }
        var name: String { self == .hand ? "By hand" : "Work it out" }
    }

    @Bindable var model: HealthModel
    let onDone: () -> Void
    @State private var chosenMode: Mode?
    @State private var energy = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var steps = ""

    var body: some View {
        let mode = chosenMode ?? (model.settings.goalsSet ? .hand : .work)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    FilterPills(Mode.allCases, selection: Binding(get: { mode }, set: { chosenMode = $0 })) { $0.name }
                    if mode == .work {
                        GoalCalculatorView(model: model, onDone: onDone)
                    } else {
                        GlassGroup {
                            field("Energy", unit: model.units.energy.symbol, text: $energy)
                            divider
                            field("Protein", unit: "g", text: $protein)
                            divider
                            field("Carbs", unit: "g", text: $carbs)
                            divider
                            field("Fat", unit: "g", text: $fat)
                            divider
                            field("Steps", unit: "", text: $steps)
                        }
                        HeaderPill("Save goals", isProminent: true, expands: true) { Task { await save() } }
                            .disabled(typed == nil)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Goals", onClose: onDone)
        }
        .onAppear(perform: fill)
        .onChange(of: model.goals) { fill() }
    }

    private var divider: some View { Divider().overlay(Theme.current.highlight.color) }

    private func field(_ name: String, unit: String, text: Binding<String>) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            Text(name)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            TextField(name, text: text, prompt: placeholder(name))
                .font(Typeface.body)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(theme.textPrimary.color)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .frame(maxWidth: Space.s8 + Space.s6)
            // Always there, even empty, so every number lines up.
            Text(unit)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: Space.s6, alignment: .leading)
        }
        .padding(.vertical, Space.s3)
    }

    private func fill() {
        let goals = model.goals
        // Grouped with commas, which `typed` takes out again.
        let grouped = IntegerFormatStyle<Int>.number.locale(Locale(identifier: "en_US"))
        energy = model.units.energyValue(goals.kilocalories).formatted(grouped)
        protein = "\(Int(goals.protein.rounded()))"
        carbs = "\(Int(goals.carbs.rounded()))"
        fat = "\(Int(goals.fat.rounded()))"
        steps = goals.steps.formatted(grouped)
    }

    /// The goals as typed, or nil while any field isn't a number.
    private var typed: HealthGoals? {
        func number(_ text: String) -> Double? { Double(text.filter { !$0.isWhitespace && $0 != "," }) }
        guard let energy = number(energy), let protein = number(protein), let carbs = number(carbs),
              let fat = number(fat), let steps = number(steps) else { return nil }
        let goals = HealthGoals(
            kilocalories: model.units.kilocalories(from: energy), protein: protein, carbs: carbs, fat: fat, steps: Int(steps)
        )
        // Unchanged energy typed in kJ comes back a fraction off; keep the saved figure then.
        var result = goals.clamped
        if model.units.energyValue(model.goals.kilocalories) == Int(energy) { result.kilocalories = model.goals.kilocalories }
        return result
    }

    private func save() async {
        guard let typed else { return }
        await model.setGoals(typed)
        fill()
    }
}

/// The goal calculator (issue 304, answer 9): weight, height, age, which formula, activity and aim, with the
/// goals it gives shown live before they're used.
struct GoalCalculatorView: View {
    let model: HealthModel
    let onDone: () -> Void
    @State private var editsBody = false
    @State private var weight = ""
    @State private var height = ""
    @State private var feet = ""
    @State private var inches = ""
    @State private var age = ""
    @State private var formula = BodyDetails.Formula.female
    @State private var activity = BodyDetails.Activity.light
    @State private var aim = BodyDetails.Aim.keep

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s4) {
                GlassGroup {
                    Button { editsBody.toggle() } label: {
                        SideBySide(alignment: .center) {
                            Text("Weight, height, age").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(bodySummary).font(Typeface.caption).monospacedDigit().foregroundStyle(theme.textSecondary.color)
                        }
                        .padding(.vertical, Space.s3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    if editsBody || details == nil {
                        Divider().overlay(theme.highlight.color)
                        row("Weight", unit: model.units.mass.symbol, text: $weight)
                        if let kilograms = model.appleHealthWeight {
                            HeaderPill("Use \(model.units.weight(kilograms)) from Apple Health", expands: true) {
                                weight = model.units.massValue(kilograms).formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
                            }
                            .padding(.bottom, Space.s2)
                        }
                        if model.units.length == .inch {
                            HStack(spacing: Space.s2) {
                                Text("Height").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                                Spacer(minLength: Space.s2)
                                number(text: $feet, width: Space.s6)
                                Text("ft").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                number(text: $inches, width: Space.s6)
                                Text("in").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            .padding(.vertical, Space.s3)
                        } else {
                            row("Height", unit: "cm", text: $height)
                        }
                        row("Age", unit: "years", text: $age)
                    }
                    Divider().overlay(theme.highlight.color)
                    ChoiceRow("Aim", BodyDetails.Aim.allCases, selection: $aim) { $0.name }
                    Divider().overlay(theme.highlight.color)
                    ChoiceRow("Activity", BodyDetails.Activity.allCases, selection: $activity) { $0.name }
                    Divider().overlay(theme.highlight.color)
                    // The formula has a version for female and male bodies.
                    ChoiceRow("Formula", BodyDetails.Formula.allCases, selection: $formula) { $0.name }
                }
                if let body = details {
                    let goals = GoalCalculator.goals(for: body, steps: model.goals.steps)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(model.units.energyValue(goals.kilocalories).formatted())
                            .font(Typeface.number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                        Text(Self.math(GoalCalculator.working(for: body), units: model.units))
                            .font(Typeface.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(Int(goals.protein)) g protein · \(Int(goals.carbs)) g carbs · \(Int(goals.fat)) g fat")
                            .font(Typeface.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
                    HeaderPill("Use this", isProminent: true, expands: true) {
                        Task {
                            await model.setGoals(goals, body: body)
                            onDone()
                        }
                    }
                }
            }
        }
        .onAppear(perform: fill)
    }

    /// "calories a day: 1,740 at rest and 260 for moving", with what the aim takes away or adds.
    static func math(_ working: GoalCalculator.Working, units: HealthUnits) -> String {
        let what = units.energy == .kJ ? "kJ" : "calories"
        var text = "\(what) a day: \(units.energyValue(working.resting).formatted()) at rest and \(units.energyValue(working.moving).formatted()) for moving"
        if working.change < 0 { text += ", less \(units.energyValue(-working.change).formatted()) to lose" }
        if working.change > 0 { text += ", plus \(units.energyValue(working.change).formatted()) to gain" }
        if working.raised { text += ", raised to \(units.energyValue(working.total).formatted()), the least we suggest" }
        return text
    }

    private var bodySummary: String {
        guard let body = details else { return "" }
        let units = model.units
        return "\(units.weight(body.kilograms)), \(units.height(body.centimetres)), \(body.age)"
    }

    private func row(_ name: String, unit: String, text: Binding<String>) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            Text(name).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            number(text: text, width: Space.s8 + Space.s4)
            Text(unit)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: Space.s7, alignment: .leading)
        }
        .padding(.vertical, Space.s3)
    }

    private func number(text: Binding<String>, width: CGFloat) -> some View {
        // A faint 0 until typed in, so an empty row still reads as a field.
        TextField("", text: text, prompt: placeholder("0"))
            .font(Typeface.body)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .foregroundStyle(Theme.current.textPrimary.color)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .frame(maxWidth: width)
    }

    private static func parse(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    /// The details as typed, in kg and cm, or nil until they make sense.
    private var details: BodyDetails? {
        guard let weight = Self.parse(weight), let age = Self.parse(age) else { return nil }
        let centimetres: Double
        if model.units.length == .inch {
            guard let feet = Self.parse(feet) else { return nil }
            centimetres = model.units.centimetres(from: feet * 12 + (Self.parse(inches) ?? 0))
        } else {
            guard let height = Self.parse(height) else { return nil }
            centimetres = height
        }
        let body = BodyDetails(
            kilograms: model.units.kilograms(from: weight), centimetres: centimetres, age: Int(age),
            formula: formula, activity: activity, aim: aim
        )
        return body.isSensible ? body : nil
    }

    /// Starts from the details used last time, else the latest weigh-in from Apple Health.
    private func fill() {
        let units = model.units
        if let body = model.calculatorStart {
            formula = body.formula
            activity = body.activity
            aim = body.aim
            age = "\(body.age)"
            setHeight(body.centimetres)
        }
        if let kilograms = model.calculatorStart?.kilograms {
            weight = units.massValue(kilograms).formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        }
    }

    private func setHeight(_ centimetres: Double) {
        if model.units.length == .inch {
            let total = Int((centimetres / 2.54).rounded())
            feet = "\(total / 12)"
            inches = "\(total % 12)"
        } else {
            height = "\(Int(centimetres.rounded()))"
        }
    }
}

/// Weight, height and energy units. The weight choice is the one Weather and Hiking share.
struct HealthUnitsSheet: View {
    @Bindable var model: HealthModel
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                GlassGroup {
                    VStack(spacing: Space.s2) {
                        ChoiceRow("Weight", HealthUnits.Mass.allCases, selection: $model.units.mass) { $0.symbol }
                        ChoiceRow("Height", HealthUnits.Length.allCases, selection: $model.units.length) { $0.symbol }
                        ChoiceRow("Energy", HealthUnits.Energy.allCases, selection: $model.units.energy) { $0.symbol }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Units", onClose: onDone)
        }
    }
}

/// The evening reminder (mockup "hremind"): food and steps, and when.
struct HealthReminderSheet: View {
    let model: HealthModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                GlassGroup {
                    toggle("Food goal", keys: ["calories", "protein"])
                    Divider().overlay(theme.highlight.color)
                    toggle("Steps goal", keys: ["steps"])
                    Divider().overlay(theme.highlight.color)
                    ChoiceRow("At", Array(Set([18, 19, 20, 21, 22].map { $0 * 60 } + [model.reminderMinutes])).sorted(), selection: Binding(
                        get: { model.reminderMinutes },
                        set: { minutes in Task { await model.setReminderTime(minutes: minutes) } }
                    )) { minutes in
                        HealthClock.time(Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date())
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Evening reminder", onClose: onDone)
        }
    }

    private func toggle(_ title: String, keys: [String]) -> some View {
        let theme = Theme.current
        let hub = NotificationHub.shared
        let kinds = NotificationHub.healthGoalKinds.filter { keys.contains($0.key) }
        return Toggle(title, isOn: Binding(
            get: { hub.preferences.isOn(.health) && kinds.contains(where: hub.allows) },
            set: { on in
                for kind in kinds { hub.preferences.set(kind, on: on) }
                if on { hub.preferences.set(.health, on: true) }
                Task { await model.planGoalReminders() }
            }
        ))
        .font(Typeface.callout)
        .tint(theme.accent.color)
        .padding(.vertical, Space.s3)
    }
}

/// The person's own data, out as two files.
struct HealthExportSheet: View {
    let model: HealthModel
    let onDone: () -> Void
    @State private var exportFiles: HealthExportFiles?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HeaderPill("Export food diary and workouts", systemImage: "square.and.arrow.up", expands: true) { exportFiles = model.exportFiles() }
                    ExportWarning("copy", extra: "It’s two CSV files, in your units.")
                    Text("Your goals, diary, workouts, routines and own foods sync to your other devices, encrypted on this iPhone first. Apple Health's numbers never leave it.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    SectionLabel("Data sources")
                    Text("Foods: USDA FoodData Central (public domain) and Open Food Facts (Open Database License, openfoodfacts.org). Exercises: free-exercise-db by yuhonas (public domain).")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Export", onClose: onDone)
            #if os(iOS)
            .sheet(item: $exportFiles, onDismiss: { HealthExportFiles.clearAll() }) { files in
                SystemShareSheet(items: files.urls)
            }
            #endif
        }
    }
}
