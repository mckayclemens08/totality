import SwiftUI
import TotalityCore
import TotalityUI

/// Adding food (mockup screen 4b): search with a barcode button, results, recent and saved foods, then a
/// serving picker with live numbers.
struct AddFoodSheet: View {
    @Bindable var model: HealthModel
    let meal: Meal
    let date: Date
    var scans = false
    let onDone: () -> Void

    enum Scope: String, CaseIterable, Identifiable {
        case recent, yours, all
        var id: String { rawValue }
        var name: String { rawValue.capitalized }
    }

    @State private var chosenScope: Scope?

    @State private var query = ""
    @State private var results: [FoodItem] = []
    @State private var searching = false
    @State private var problem: String?
    /// Set when the problem came from a barcode lookup the server didn't answer, so Try again looks it up
    /// again instead of running an empty search. Nil after a search, or when the barcode simply isn't known.
    @State private var failedBarcode: String?
    @State private var canRetry = false
    @State private var path: [FoodItem] = []
    @State private var scanning = false
    @State private var making = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    SearchBox("Search foods", text: $query)
                        .onSubmit {
                            chosenScope = .all
                            if model.toldFoodSearch { Task { await search() } } else { asking = true }
                        }
                    FilterPills(Scope.allCases, selection: Binding(get: { scope }, set: { chosenScope = $0 })) { $0.name }
                    if searching {
                        LoadingCard("Food", status: "Searching")
                    }
                    switch scope {
                    case .recent: recentList(recent)
                    case .yours: list(yours)
                    case .all:
                        if query.isEmpty {
                            recentList(recent)
                            if !yours.isEmpty {
                                SectionLabel("Your foods")
                                list(yours)
                            }
                        }
                    }
                    if !results.isEmpty, searchesDatabases {
                        list(results)
                    } else if searchesDatabases, !searching, problem == nil, didSearch {
                        HealthNote("Nothing found for “\(query)”. Try fewer words, or make it yourself.")
                    }
                    // Without an answer it says so here, where the results would be, over what's already kept.
                    if !searching, let problem {
                        ProblemCard("Search didn't work", systemImage: "wifi.slash", detail: problem) {
                            if canRetry {
                                HeaderPill("Try again", isProminent: true) {
                                    Task {
                                        if let code = failedBarcode { await lookUp(code) } else { await search() }
                                    }
                                }
                            }
                        }
                        if scope == .all, !query.isEmpty {
                            recentList(model.recentEntries)
                            if !model.savedFoods.isEmpty {
                                SectionLabel("Your foods")
                                list(model.savedFoods)
                            }
                        }
                    }
                    if searchesDatabases, !model.toldFoodSearch {
                        HeaderPill("Search food databases", systemImage: "magnifyingglass", expands: true) { asking = true }
                    }
                    HeaderPill("Make your own food", systemImage: "plus", expands: true) { making = true }
                    Text("Open Food Facts and USDA. A search sends only your words, through Totality's server.")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .safeAreaInset(edge: .bottom) { ForgetFoodBar(model: model) }
            .sheetHeader("Add to \(meal.name)", close: "Back", onClose: onDone) {
                #if os(iOS)
                if BarcodeScanner.isAvailable {
                    HeaderButton("Scan a barcode", systemImage: "barcode.viewfinder") { scanning = true }
                }
                #endif
            }
            .onAppear {
                #if os(iOS)
                if scans, BarcodeScanner.isAvailable, path.isEmpty, !didScan { didScan = true; scanning = true }
                #endif
            }
            .navigationDestination(for: FoodItem.self) { food in
                ServingPicker(
                    model: model, food: food, meal: meal, existing: nil, date: date,
                    last: model.recentEntries.first { $0.food.id == food.id }, onDone: onDone
                )
            }
            .alert("Search food databases?", isPresented: $asking) {
                Button("Search") {
                    Task {
                        await model.acknowledgeFoodSearch()
                        chosenScope = .all
                        await search()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.searchDisclosure)
            }
            .task(id: "\(searchesDatabases) \(query)") {
                // Searches once typing pauses, only for words the person's own foods don't answer or
                // when they ask for all.
                guard searchesDatabases else {
                    results = []
                    problem = nil
                    return
                }
                try? await Task.sleep(for: Motion.askingPause)
                guard !Task.isCancelled else { return }
                await search()
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $scanning) {
                BarcodeScanner { code in
                    scanning = false
                    Task { await lookUp(code) }
                } onCancel: { scanning = false }
            }
            #endif
            .sheet(isPresented: $making) {
                CustomFoodSheet(model: model) { food in
                    making = false
                    if let food { path.append(food) }
                }
            }
        }
    }

    @State private var didSearch = false
    @State private var asking = false
    static let searchDisclosure = "Your words go to Open Food Facts and USDA, through Totality's server."
    @State private var didScan = false

    private var scope: Scope {
        chosenScope ?? (!model.recentEntries.isEmpty ? .recent : model.savedFoods.isEmpty ? .all : .yours)
    }

    private func matches(_ food: FoodItem) -> Bool {
        query.isEmpty || food.name.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces))
    }

    private var recent: [FoodEntry] { model.recentEntries.filter { matches($0.food) } }
    private var yours: [FoodItem] { model.savedFoods.filter(matches) }

    private var searchesDatabases: Bool {
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { return false }
        return scope == .all || (recent.isEmpty && yours.isEmpty)
    }

    @ViewBuilder
    private func recentList(_ recent: [FoodEntry]) -> some View {
        if !recent.isEmpty {
            GlassGroup {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().overlay(Theme.current.highlight.color) }
                    HStack(spacing: Space.s2) {
                        NavigationLink(value: entry.food) { FoodRow(food: entry.food, units: model.units, last: entry) }
                            .buttonStyle(SoftPress())
                        // Eaten before: one tap logs the same amount again.
                        Button {
                            Task {
                                await model.addAgain(entry, meal: meal, on: date)
                                onDone()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(Typeface.body.weight(.medium))
                                .foregroundStyle(Theme.current.textPrimary.color)
                                .touchTarget()
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityLabel("Add \(entry.food.name), \(entry.amountText)")
                    }
                    .contextMenu { forget(entry.food) }
                }
            }
        }
    }

    @ViewBuilder
    private func forget(_ food: FoodItem) -> some View {
        if food.source == .custom {
            Button("Delete food", systemImage: "trash", role: .destructive) {
                Task { await model.requestForget(food) }
            }
        }
    }

    private func list(_ foods: [FoodItem]) -> some View {
        GlassGroup {
            ForEach(Array(foods.enumerated()), id: \.element.id) { index, food in
                if index > 0 { Divider().overlay(Theme.current.highlight.color) }
                NavigationLink(value: food) { FoodRow(food: food, units: model.units) }
                    .buttonStyle(SoftPress())
                    .contextMenu { forget(food) }
            }
        }
    }

    private func search() async {
        let words = query
        searching = true
        problem = nil
        failedBarcode = nil
        canRetry = false
        defer { searching = false }
        do {
            guard let found = try await model.searchOutside(words), words == query else { return }
            results = found
            didSearch = true
        } catch is CancellationError {
        } catch let error as FoodLookupError {
            problem = Self.words(for: error)
            canRetry = true
        } catch {
            problem = Self.words(for: .unavailable)
            canRetry = true
        }
    }

    private func lookUp(_ code: String) async {
        searching = true
        problem = nil
        failedBarcode = code
        canRetry = false
        defer { searching = false }
        do {
            if let food = try await model.lookUpBarcode(code) {
                path.append(food)
            } else {
                problem = "No food database knows that barcode yet. You can make it yourself."
            }
        } catch let error as FoodLookupError {
            problem = Self.words(for: error)
            canRetry = true
        } catch {
            problem = Self.words(for: .unavailable)
            canRetry = true
        }
    }

    static func words(for error: FoodLookupError) -> String {
        switch error {
        case .offline: "You're offline. Recent and saved foods still work."
        case .signedOut: "Sign in to search foods. Recent and saved foods still work."
        case .limitReached: "That's a lot of searching for now. Try again in a minute."
        case .unavailable: "The food databases didn't answer. Try again, or make the food yourself."
        }
    }
}

struct FoodRow: View {
    let food: FoodItem
    let units: HealthUnits
    /// When it was eaten before, the row shows that amount.
    var last: FoodEntry?

    var body: some View {
        let theme = Theme.current
        let serving = food.servings.first
        let grams = serving?.grams ?? 100
        let n = last?.nutrients ?? food.nutrients(grams: grams)
        var detail = last?.amountText ?? serving.map { "\($0.name)" } ?? "100 g"
        if food.source == .custom { detail += " · yours" }
        if n.protein >= 1 { detail += " · \(Int(n.protein.rounded())) g protein" }
        if let brand = food.brand, !brand.isEmpty { detail = brand + " · " + detail }
        return HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(food.name)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            Text(units.energyValue(n.kilocalories).formatted())
                .font(Typeface.body)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }
}

/// How much was eaten, in grams, ounces or one of the food's servings, with the numbers as they'll be logged.
struct ServingPicker: View {
    enum Unit: Hashable { case grams, ounces, serving(Int) }

    @Bindable var model: HealthModel
    let food: FoodItem
    @State var meal: Meal
    let existing: FoodEntry?
    let date: Date
    let onDone: () -> Void

    @State private var unit = Unit.grams
    @State private var amount = ""
    @State private var confirmsRemoval = false

    init(model: HealthModel, food: FoodItem, meal: Meal, existing: FoodEntry?, date: Date, last: FoodEntry? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.food = food
        _meal = State(initialValue: meal)
        self.existing = existing
        self.date = date
        self.onDone = onDone
        let before = existing ?? last
        if let existing = before, let serving = existing.serving, let index = food.servings.firstIndex(of: serving) {
            _unit = State(initialValue: .serving(index))
            _amount = State(initialValue: FoodText.number(existing.servingCount))
        } else if let existing = before {
            _amount = State(initialValue: FoodText.number(existing.grams))
        } else if !food.servings.isEmpty {
            _unit = State(initialValue: .serving(0))
            _amount = State(initialValue: "1")
        } else {
            _amount = State(initialValue: "100")
        }
    }

    private static let gramsPerOunce = 28.349523125

    private var grams: Double {
        let value = HealthNumbers.parse(amount) ?? 0
        switch unit {
        case .grams: return value
        case .ounces: return value * Self.gramsPerOunce
        case .serving(let index): return value * (food.servings.indices.contains(index) ? food.servings[index].grams : 0)
        }
    }

    private var units: [Unit] { [.grams, .ounces] + food.servings.indices.map { Unit.serving($0) } }

    private func label(_ unit: Unit) -> String {
        switch unit {
        case .grams: "g"
        case .ounces: "oz"
        case .serving(let index): food.servings[index].name
        }
    }

    var body: some View {
        let theme = Theme.current
        let n = food.nutrients(grams: grams)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(food.name)
                        .font(Typeface.title)
                        .foregroundStyle(theme.textPrimary.color)
                    if let brand = food.brand, !brand.isEmpty {
                        Text(brand).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                FilterPills(units, selection: $unit, title: label)
                    .onChange(of: unit) { old, new in convert(from: old, to: new) }
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    HealthNumberField(prompt: "0", text: $amount, width: Space.s8 + Space.s6)
                    Text(unit == .grams ? "g" : unit == .ounces ? "oz" : "×")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(model.units.energyValue(n.kilocalories).formatted())
                            .font(Typeface.number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                        Text(model.units.energy.symbol)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                SideBySide {
                    HealthFigure(value: "\(Int(n.protein.rounded())) g", label: "protein")
                    HealthFigure(value: "\(Int(n.carbs.rounded())) g", label: "carbs")
                    HealthFigure(value: "\(Int(n.fat.rounded())) g", label: "fat")
                }
                .itemCard()
                SectionLabel("Meal")
                FilterPills(Meal.allCases, selection: $meal) { $0.name }
                HeaderPill(existing == nil ? "Add to \(meal.name)" : "Save", isProminent: true, expands: true) {
                    Task { await save() }
                }
                .disabled(grams <= 0)
                if let existing {
                    HeaderPill("Delete permanently", systemImage: "trash", expands: true) { confirmsRemoval = true }
                        .confirmationDialog(
                            "Delete the food entry for “\(food.name)”?",
                            isPresented: $confirmsRemoval,
                            titleVisibility: .visible
                        ) {
                            Button("Delete permanently", role: .destructive) {
                                Task {
                                    await model.removeFood(existing, on: date)
                                    onDone()
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                }
                if food.source == .custom, existing == nil {
                    HealthNote("Your own food. It's kept with your Health items and synced, sealed.")
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .modifier(ServingHeader(isEditing: existing != nil, onClose: onDone))
    }

    /// Keeps the same amount of food when the unit changes.
    private func convert(from old: Unit, to new: Unit) {
        let value = HealthNumbers.parse(amount) ?? 0
        let before: Double
        switch old {
        case .grams: before = value
        case .ounces: before = value * Self.gramsPerOunce
        case .serving(let index): before = value * food.servings[index].grams
        }
        switch new {
        case .grams: amount = FoodText.number(before.rounded())
        case .ounces: amount = FoodText.number((before / Self.gramsPerOunce * 10).rounded() / 10)
        case .serving(let index):
            let each = food.servings[index].grams
            amount = each > 0 ? FoodText.number((before / each * 4).rounded() / 4) : "1"
        }
    }

    private func save() async {
        guard grams > 0 else { return }
        var serving: Serving?
        var count = 1.0
        if case .serving(let index) = unit {
            serving = food.servings[index]
            count = HealthNumbers.parse(amount) ?? 1
        }
        if var entry = existing {
            entry.meal = meal
            entry.grams = grams
            entry.serving = serving
            entry.servingCount = count
            await model.updateFood(entry, on: date)
        } else {
            await model.addFood(food, grams: grams, serving: serving, count: count, meal: meal, on: date)
        }
        onDone()
    }
}

/// A food of the person's own: a name and what one serving holds.
struct CustomFoodSheet: View {
    @Bindable var model: HealthModel
    let onDone: (FoodItem?) -> Void

    @State private var name = ""
    @State private var servingName = "1 serving"
    @State private var grams = "100"
    @State private var energy = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var confirmsDiscard = false

    private var hasChanges: Bool {
        !name.isEmpty || servingName != "1 serving" || grams != "100"
            || !energy.isEmpty || !protein.isEmpty || !carbs.isEmpty || !fat.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    TextField("", text: $name, prompt: placeholder("Name, such as Mum's lasagne"))
                        .font(Typeface.body)
                        .raisedField()
                    SectionLabel("One serving")
                    TextField("", text: $servingName, prompt: placeholder("Serving, such as 1 slice"))
                        .font(Typeface.body)
                        .raisedField()
                    GlassGroup {
                        row("Weighs", unit: "g", text: $grams)
                        Divider().overlay(Theme.current.highlight.color)
                        row("Energy", unit: model.units.energy.symbol, text: $energy)
                        Divider().overlay(Theme.current.highlight.color)
                        row("Protein", unit: "g", text: $protein)
                        Divider().overlay(Theme.current.highlight.color)
                        row("Carbs", unit: "g", text: $carbs)
                        Divider().overlay(Theme.current.highlight.color)
                        row("Fat", unit: "g", text: $fat)
                    }
                    HealthNote("Kept with your Health items, encrypted on this iPhone before it syncs.")
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Your own food", close: "Cancel", onClose: {
                if hasChanges { confirmsDiscard = true } else { onDone(nil) }
            }) {
                HeaderPill("Save", isProminent: true) { Task { await save() } }
                    .disabled(made == nil)
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("Discard this custom food draft?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { onDone(nil) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ title: String, unit: String, text: Binding<String>) -> some View {
        HStack(spacing: Space.s2) {
            Text(title).font(Typeface.callout).foregroundStyle(Theme.current.textPrimary.color)
            Spacer()
            HealthNumberField(prompt: "0", text: text)
            Text(unit).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color).frame(width: Space.s6, alignment: .leading)
        }
        .padding(.vertical, Space.s2)
    }

    private var made: FoodItem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let weight = HealthNumbers.parse(grams), weight > 0 else { return nil }
        let each = Nutrients(
            kilocalories: model.units.kilocalories(from: HealthNumbers.parse(energy) ?? 0),
            protein: HealthNumbers.parse(protein) ?? 0, carbs: HealthNumbers.parse(carbs) ?? 0, fat: HealthNumbers.parse(fat) ?? 0
        )
        guard !each.isEmpty else { return nil }
        let label = servingName.trimmingCharacters(in: .whitespacesAndNewlines)
        return FoodItem.custom(
            name: trimmed, per100g: each.scaled(by: 100 / weight),
            servings: [Serving(name: label.isEmpty ? "1 serving" : label, grams: weight)]
        )
    }

    private func save() async {
        guard let food = made else { return }
        await model.saveFood(food)
        onDone(food)
    }
}

/// Editing an entry opens this in its own sheet, with ✕; adding one opens it from the food list, with Back.
private struct ServingHeader: ViewModifier {
    let isEditing: Bool
    let onClose: () -> Void

    func body(content: Content) -> some View {
        if isEditing {
            content.sheetHeader("Edit", close: "Cancel", onClose: onClose)
        } else {
            content.pushedHeader("Amount")
        }
    }
}
