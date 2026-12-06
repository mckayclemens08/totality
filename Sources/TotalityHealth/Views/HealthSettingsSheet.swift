import SwiftUI
import TotalityUI

/// Health's settings (mockup screen 7's Health section, kept in Health until Account can host it): goals set
/// by hand or worked out, units, and Apple Health access.
struct HealthSettingsSheet: View {
    @Bindable var model: HealthModel
    let onDone: () -> Void
    @State private var energy = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var steps = ""
    @State private var showsCalculator = false
    @State private var exportFiles: HealthExportFiles?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        sectionLabel("Daily goals")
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
                        HStack(spacing: Space.s2) {
                            HeaderPill("Work them out", systemImage: "function", expands: true) { showsCalculator = true }
                            HeaderPill("Save goals", isProminent: true, expands: true) { Task { await save() } }
                                .disabled(typed == nil || typed == model.goals)
                        }
                        Text(model.settings.goalsSet
                             ? (model.keepsItems ? "Sealed on this iPhone before it syncs." : "Kept sealed on this iPhone.")
                             : (model.keepsItems ? "These are a starting point until you set your own. Sealed on this iPhone before it syncs." : "These are a starting point until you set your own. Kept sealed on this iPhone."))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        sectionLabel("Units")
                        Text("Weight").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                        FilterPills(HealthUnits.Mass.allCases, selection: $model.units.mass) { $0.symbol }
                            .padding(.horizontal, -Space.s2)
                        Text("Height").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                        FilterPills(HealthUnits.Length.allCases, selection: $model.units.length) { $0.symbol }
                            .padding(.horizontal, -Space.s2)
                        Text("Energy").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                        FilterPills(HealthUnits.Energy.allCases, selection: $model.units.energy) { $0.symbol }
                            .padding(.horizontal, -Space.s2)
                        Text("Units start from your region and stay on this iPhone.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    if model.isAvailable {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            sectionLabel("Apple Health")
                            Text(model.connected
                                 ? "Reading \(model.chosen.count) of \(HealthReadKind.allCases.count) types. To turn one off, open Settings › Health › Data Access & Devices › Totality."
                                 : "Not connected. Steps, sleep and heart rate need it; goals don't.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            if model.connected {
                                Toggle("Save workouts and food to Apple Health", isOn: Binding(
                                    get: { model.savesToHealth },
                                    set: { on in Task { await model.setSavesToHealth(on) } }
                                ))
                                .font(Typeface.callout)
                                .tint(theme.accent.color)
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }
                    if model.keepsItems {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            sectionLabel("Your data")
                            HeaderPill("Export food diary and workouts", systemImage: "square.and.arrow.up") { exportFiles = model.exportFiles() }
                            Text("Two CSV files, in your units. Your goals, diary, workouts, routines and own foods sync to your other devices, sealed on this iPhone first. Apple Health's numbers never leave it.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        sectionLabel("Data sources")
                        Text("Foods: USDA FoodData Central (public domain) and Open Food Facts (Open Database License, openfoodfacts.org). Exercises: free-exercise-db by yuhonas (public domain).")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Health settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
            }
            #if os(iOS)
            .sheet(item: $exportFiles, onDismiss: { HealthExportFiles.clearAll() }) { files in
                HealthShareSheet(items: files.urls)
            }
            #endif
            .navigationDestination(isPresented: $showsCalculator) {
                GoalCalculatorView(model: model) { showsCalculator = false }
            }
        }
        .onAppear(perform: fill)
        .onChange(of: model.goals) { fill() }
        .onChange(of: model.units.energy) { fill() }
    }

    private var divider: some View { Divider().overlay(Theme.current.highlight.color) }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private func field(_ name: String, unit: String, text: Binding<String>) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            Text(name)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            TextField(name, text: text)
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
        energy = "\(model.units.energyValue(goals.kilocalories))"
        protein = "\(Int(goals.protein.rounded()))"
        carbs = "\(Int(goals.carbs.rounded()))"
        fat = "\(Int(goals.fat.rounded()))"
        steps = "\(goals.steps)"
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
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                GlassGroup {
                    row("Weight", unit: model.units.mass.symbol, text: $weight)
                    Divider().overlay(theme.highlight.color)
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
                    Divider().overlay(theme.highlight.color)
                    row("Age", unit: "years", text: $age)
                }
                label("Formula")
                FilterPills(BodyDetails.Formula.allCases, selection: $formula) { $0.name }
                            .padding(.horizontal, -Space.s2)
                Text("The formula has a version for female and male bodies. It's only used for this arithmetic.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                label("Activity")
                GlassGroup {
                    ForEach(Array(BodyDetails.Activity.allCases.enumerated()), id: \.element) { index, level in
                        Button { activity = level } label: {
                            HStack(spacing: Space.s3) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(level.name).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                                    Text(level.detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                }
                                Spacer(minLength: Space.s2)
                                if activity == level {
                                    Image(systemName: "checkmark")
                                        .font(Typeface.callout)
                                        .foregroundStyle(theme.accent.color)
                                }
                            }
                            .padding(.vertical, Space.s3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(activity == level ? .isSelected : [])
                        if index < BodyDetails.Activity.allCases.count - 1 {
                            Divider().overlay(theme.highlight.color)
                        }
                    }
                }
                label("Aim")
                FilterPills(BodyDetails.Aim.allCases, selection: $aim) { $0.name }
                            .padding(.horizontal, -Space.s2)
                if let body = details {
                    let goals = GoalCalculator.goals(for: body, steps: model.goals.steps)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(model.units.energyText(goals.kilocalories))
                            .font(Typeface.number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                        Text("\(Int(goals.protein)) g protein · \(Int(goals.carbs)) g carbs · \(Int(goals.fat)) g fat")
                            .font(Typeface.callout.weight(.regular))
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                        Text("About \(model.units.energyText(GoalCalculator.maintenance(body))) keeps your weight. You can change any number afterwards.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .itemCard()
                    HeaderPill("Use these goals", isProminent: true, expands: true) {
                        Task {
                            await model.setGoals(goals, body: body)
                            onDone()
                        }
                    }
                } else {
                    Text("Fill in weight, height and age to see your goals.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .navigationTitle("Work out goals")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear(perform: fill)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
            .padding(.top, Space.s2)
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
        TextField("", text: text, prompt: Text("0").foregroundStyle(Theme.current.textSecondary.color))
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
        if let body = model.settings.body {
            formula = body.formula
            activity = body.activity
            aim = body.aim
            age = "\(body.age)"
            setHeight(body.centimetres)
        }
        if let kilograms = model.day?.kilograms ?? model.settings.body?.kilograms {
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
