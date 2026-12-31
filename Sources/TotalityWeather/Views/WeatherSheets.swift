import SwiftUI
import TotalityCore
import TotalityUI

/// The saved places in the person's order, where they're reordered and removed, with a search above
/// for adding a city. Only the words typed go to the search; where the person is never does.
public struct PlacesSheet: View {
    @Bindable var model: WeatherModel
    let onDone: () -> Void
    private let onPick: ((UUID) -> Void)?
    @State private var query = ""
    @State private var found: [WeatherPlace] = []
    @State private var searchProblem: String?
    /// The header's plus opens the city search; with no places it's already open.
    @State private var adding = false

    #if os(iOS)
    @State private var editMode = EditMode.inactive
    #endif

    public init(model: WeatherModel, onPick: ((UUID) -> Void)? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.onPick = onPick
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        return NavigationStack {
            List {
                if onPick != nil {
                    Section {
                        if model.phase == .loading {
                            ProgressView("Loading places…").bareListRow()
                        } else if model.places.isEmpty {
                            Text(model.phase == .failed ? "Saved places couldn’t open." : "No saved places")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                                .bareListRow()
                        } else {
                            placeRows
                        }
                    }
                } else {
                    Section {
                        if adding || model.places.isEmpty {
                            SearchBox("Search for a city", text: $query).padding(.bottom, Space.s3).bareListRow()
                        }
                        if let searchProblem {
                            Text(searchProblem)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.danger.color)
                                .bareListRow()
                        }
                        ForEach(found) { place in
                            Button {
                                Task {
                                    if await model.add(place) { onDone() }
                                }
                            } label: {
                                PlaceRow(name: place.name, detail: place.region, systemImage: "plus.circle")
                            }
                            .buttonStyle(SoftPress())
                            .glassGroupRow(GlassGroupPosition(place, in: found))
                        }
                    }
                    if query.isEmpty {
                        Section {
                            if model.usesLocation {
                                Button {
                                    model.selected = ForecastCache.here
                                    onDone()
                                } label: {
                                    PlaceCard(
                                        name: "Current location", detail: model.forecasts[ForecastCache.here]?.name, isHere: true,
                                        forecast: model.forecasts[ForecastCache.here]?.forecast, units: model.units
                                    )
                                }
                                .buttonStyle(SoftPress())
                                    .bareListRow()
                                    .swipeActions {
                                        Button("Stop using location") { model.stopUsingLocation() }
                                    }
                            } else if model.locationAccess != .denied {
                                Button {
                                    Task { await model.useMyLocation() }
                                } label: {
                                    PlaceRow(name: "Use my location", detail: "Asked only while you use the app", systemImage: "location")
                                }
                                .buttonStyle(SoftPress())
                                .glassGroupRow(.only)
                            }
                            placeRows
                                .onMove { from, to in Task { await model.move(fromOffsets: from, toOffset: to) } }
                                .onDelete { offsets in
                                    let ids = offsets.map { model.places[$0].id }
                                    Task { for id in ids { await model.remove(id) } }
                                }
                            // A plain last row, not a Section footer: a footer gets the system's own band.
                            Text("Your places are end-to-end encrypted and follow you to your other devices.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .bareListRow()
                        }
                    }
                }
            }
            .contentMargins(.top, Space.s3, for: .scrollContent)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            #if os(iOS)
            .environment(\.editMode, $editMode)
            #endif
            .sheetHeader(onPick == nil ? "Places" : "Choose a place", close: "Done", onClose: onDone) {
                if onPick == nil, !model.places.isEmpty {
                    HeaderButton("Add a place", systemImage: "plus") { withMotion(Motion.snappy) { adding.toggle() } }
                }
                #if os(iOS)
                if onPick == nil, !model.places.isEmpty {
                    HeaderPill(editMode == .active ? "Done" : "Edit") {
                        withMotion(Motion.snappy) { editMode = editMode == .active ? .inactive : .active }
                    }
                }
                #endif
            }
            .task(id: query) { if onPick == nil { await search() } }
        }
    }

    private var placeRows: some DynamicViewContent {
        ForEach(model.places) { place in
            Button {
                if let onPick {
                    onPick(place.id)
                } else {
                    model.selected = place.id.uuidString
                    onDone()
                }
            } label: {
                PlaceCard(name: place.name, detail: place.region, isHere: false, forecast: model.forecasts[place.id.uuidString]?.forecast, units: model.units)
            }
            .buttonStyle(SoftPress())
            .bareListRow()
        }
    }

    private func search() async {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard words.count >= 2 else {
            found = []
            searchProblem = nil
            return
        }
        // Wait for a pause in typing, so each letter isn't sent.
        try? await Task.sleep(for: Motion.askingPause)
        guard !Task.isCancelled else { return }
        do {
            found = try await model.search(words)
            searchProblem = found.isEmpty ? "No city by that name." : nil
        } catch WeatherError.offline {
            searchProblem = "You're offline, so cities can't be searched."
        } catch {
            guard !Task.isCancelled else { return }
            searchProblem = "The city search didn't answer. Try again in a minute."
        }
    }
}

/// One place in a list: its name, a quiet line and an icon.
/// A saved place over its own sky.
struct PlaceCard: View {
    let name: String
    let detail: String?
    let isHere: Bool
    let forecast: Forecast?
    let units: WeatherUnits

    var body: some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.s2) {
                    if isHere { Image(systemName: "location.fill") }
                    Text(name)
                }
                .font(Typeface.headline)
                if let line = forecast?.now.condition.name ?? detail, !line.isEmpty {
                    Text(line).font(Typeface.caption)
                }
            }
            Spacer(minLength: Space.s2)
            if let forecast {
                Text(units.temp(forecast.now.temperature))
                    .font(Typeface.display)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .foregroundStyle(SkyTone.ink.color)
        .padding(Space.s4)
        .frame(maxWidth: .infinity, minHeight: Metric.headerButton * 3, alignment: .leading)
        .background {
            ZStack {
                WeatherSky(forecast?.sky(at: Date()) ?? SkyScene(.cloudy), snowCap: false)
                SkyTone.shade.color
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .padding(.bottom, Space.s3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct PlaceRow: View {
    let name: String
    let detail: String?
    let systemImage: String?

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(theme.accent.color)
                    .font(Typeface.body).fixedIcon()
                    .frame(width: Space.s5)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(Typeface.body.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Units and alerts, kept on this iPhone.
/// "Alert me": what makes a notification.
struct WeatherSettingsSheet: View {
    @Bindable var model: WeatherModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            Toggle(isOn: Binding(get: { model.alertsOn }, set: { on in Task { await model.setAlerts(on) } })) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text("Severe weather").font(Typeface.body)
                                    Text("Rings during quiet hours")
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            Divider()
                            Toggle("Rain in the next hour", isOn: Binding(get: { model.rainAlertsOn }, set: { on in Task { await model.setRainAlerts(on) } }))
                                .font(Typeface.body)
                        }
                        .tint(theme.accent.color)
                    }
                    Text("Severe warnings come from the National Weather Service, in the US only. Your iPhone checks for them itself, so Totality’s server never learns your places.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Alert me", close: "Done", onClose: onDone)
        }
    }
}

/// The one units choice Weather, Hiking and Health share.
struct UnitsSheet: View {
    @Bindable var model: WeatherModel
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                GlassGroup {
                    VStack(spacing: Space.s2) {
                        ChoiceRow("Temperature", AppUnits.Temperature.allCases, selection: choice(\.temperature)) { $0.title }
                        ChoiceRow("Wind", AppUnits.Wind.allCases, selection: choice(\.wind)) { $0.title }
                        ChoiceRow("Distance", AppUnits.Distance.allCases, selection: choice(\.distance)) { $0.title }
                        ChoiceRow("Weight", AppUnits.Weight.allCases, selection: choice(\.weight)) { $0.symbol }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Units", close: "Done", onClose: onDone)
        }
    }

    private func choice<Value>(_ path: WritableKeyPath<AppUnits, Value>) -> Binding<Value> {
        Binding(get: { model.appUnits[keyPath: path] }, set: { value in
            var units = model.appUnits
            units[keyPath: path] = value
            model.appUnits = units
        })
    }
}

/// A label and a figure to each line.
private struct SheetLine: View {
    var systemImage: String?
    let label: String
    let value: String

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(theme.blue.color)
                    .font(Typeface.body).fixedIcon()
                    .frame(width: Space.s5)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(value)
                .font(Typeface.callout)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(minHeight: Metric.headerButton)
        .accessibilityElement(children: .combine)
    }
}

struct DaySheet: View {
    let day: Forecast.Day
    let forecast: Forecast
    let place: String
    let units: WeatherUnits
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        let zone = forecast.zone
        let hours = forecast.hours(on: day)
        let chance = day.chance >= 10 ? " · \(Int(day.chance.rounded()))% chance" : ""
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    GlassGroup {
                        VStack(spacing: 0) {
                            SheetLine(systemImage: day.condition.systemImage(), label: "\(day.condition.name) in \(place)",
                                      value: "\(units.temp(day.high)) / \(units.temp(day.low))\(chance)")
                            if let sunrise = day.sunrise { SheetLine(systemImage: "sunrise", label: "Sunrise", value: WeatherClock.time(sunrise, in: zone)) }
                            if let sunset = day.sunset { SheetLine(systemImage: "sunset", label: "Sunset", value: WeatherClock.time(sunset, in: zone)) }
                            if let uv = day.uvMax { SheetLine(systemImage: "sun.max", label: "UV", value: "\(Int(uv.rounded())) · \(WeatherHomeView.uvWords(uv))") }
                        }
                    }
                    if hours.isEmpty {
                        Text("Hour by hour isn't known this far ahead.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    } else {
                        GlassGroup {
                            VStack(spacing: 0) {
                                ForEach(hours) { hour in
                                    let wet = hour.chance >= 10 ? "\(Int(hour.chance.rounded()))% · " : ""
                                    SheetLine(systemImage: hour.condition.systemImage(isDaylight: hour.isDaylight),
                                              label: WeatherClock.hour(hour.time, in: zone), value: wet + units.temp(hour.temperature))
                                        .accessibilityLabel("\(WeatherClock.hour(hour.time, in: zone)), \(hour.condition.name), \(wet)\(units.temp(hour.temperature))")
                                    if hour.id != hours.last?.id { Divider() }
                                }
                            }
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(WeatherClock.sheetDay(day.date, in: zone), close: "Done", onClose: onDone)
        }
    }
}

struct MetricChoice: Identifiable {
    let metric: WeatherMetric
    let forecast: Forecast
    let date: Date
    var id: String { metric.rawValue }
}

struct MetricSheet: View {
    let choice: MetricChoice
    let units: WeatherUnits
    let onDone: () -> Void

    var body: some View {
        let lines = choice.metric.lines(choice.forecast, units: units, at: choice.date)
        NavigationStack {
            ScrollView {
                GlassGroup {
                    VStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            SheetLine(label: line.label, value: line.value)
                            if index < lines.count - 1 { Divider() }
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(choice.metric.title, close: "Done", onClose: onDone)
        }
    }
}

struct AlertSheet: View {
    let alert: WeatherAlert
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text(alert.headline)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.danger.color)
                    if let ends = alert.ends {
                        Text("Until \(ends.formatted(date: .abbreviated, time: .shortened))")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text(alert.details)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .textSelection(.enabled)
                    Text("From \(alert.issuer)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Backdrop())
            .sheetHeader(alert.event, close: "Done", onClose: onDone)
        }
    }
}

/// The places on a map, each with its temperature. Apple's map is free in the app. There's no radar layer:
/// RainViewer's free radar is for personal and educational use only, so it waits for the owner (issue 203).
