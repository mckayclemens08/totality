import SwiftUI
import TotalityCore
import TotalityUI

/// Weather's screen, as on the approved canvas (artboard Main): Home and Places in the header, then the
/// place's name, the big temperature, the next-hour line, the hours, the ten days and the details. Swipe
/// sideways between places. Pull down to refresh.
public struct WeatherHomeView: View {
    @Bindable private var model: WeatherModel
    private let onClose: (() -> Void)?
    @State private var showsPlaces = false
    @State private var showsSettings = false
    @State private var bottomInset: CGFloat = 0
    @State private var showsMap = false
    @State private var openDay: DayChoice?
    @State private var openAlert: WeatherAlert?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(model: WeatherModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    struct DayChoice: Identifiable {
        let day: Forecast.Day
        let forecast: Forecast
        let place: String
        var id: Date { day.date }
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            header
            content
        }
        .background(Backdrop())
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.addPlace, ready: model.phase == .ready) { showsPlaces = true }
        .task {
            if model.phase == .loading { await model.load() }
            guard !Task.isCancelled else { return }
            openRequests()
            await model.useAutomaticLocation()
        }
        .onDisappear { model.endPresentation() }
        .onChange(of: model.requestedPlace) { openRequests() }
        .onChange(of: model.requestedAlert) { openRequests() }
        .onChange(of: model.phase) { openRequests() }
        .onChange(of: model.forecasts.map { "\($0.key):\($0.value.forecast.fetchedAt.timeIntervalSince1970)" }) { openRequests() }
        .alert("Weather", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .sheet(isPresented: $showsPlaces) {
            PlacesSheet(model: model, onDone: { showsPlaces = false })
        }
        .sheet(isPresented: $showsSettings) {
            WeatherSettingsSheet(model: model) { showsSettings = false }
        }
        .sheet(isPresented: $showsMap) {
            PlacesMapSheet(model: model) { showsMap = false }
        }
        .sheet(item: $openDay) { choice in
            DaySheet(day: choice.day, forecast: choice.forecast, place: choice.place, units: model.units) { openDay = nil }
        }
        .sheet(item: $openAlert) { alert in
            AlertSheet(alert: alert) { openAlert = nil }
        }
    }

    private func openRequests() {
        model.openRequested()
        if let alert = model.takeRequestedAlert() {
            openDay = nil
            openAlert = alert
        }
    }

    /// The canvas header: back, "Weather" centred, Places, and a More menu holding Ask, the map and
    /// settings, so the title stays centred.
    private var header: some View {
        let ask = model.current.map { AIAskContext(id: $0.key, module: .weather) }
            ?? AIAskContext(module: .weather)
        return ModuleHeader("Weather", onBack: onClose) {
            if model.phase == .ready {
                HeaderMenu("More", systemImage: "ellipsis") {
                    AskTotalityMenuButton(context: ask)
                    Divider()
                    Button("Map", systemImage: "map") { showsMap = true }
                    Button("Weather settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                }
                HeaderButton("Places", systemImage: "list.bullet") { showsPlaces = true }
            } else {
                AskTotalityButton(context: ask)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ScrollView {
                LoadingCard("Weather", status: "Opening your saved places")
                    .padding(Space.s4)
            }
            .topScrollFade()
        case .failed:
            ScrollView {
                ProblemCard(
                    "Weather can't open", systemImage: "lock.slash",
                    detail: "Your places couldn't be read on this device. Your other content isn't affected."
                )
                .padding(Space.s4)
            }
        case .ready:
            if model.isEmpty {
                ScrollView { emptyState.padding(Space.s4) }
                    .refreshable { await model.pull() }
            } else {
                pages
            }
        }
    }

    // MARK: Places, side by side

    private var pages: some View {
        TabView(selection: Binding(get: { model.current?.key ?? "" }, set: { model.selected = $0 })) {
            ForEach(model.shown) { shown in
                ScrollView {
                    page(shown)
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s4)
                        .padding(.bottom, bottomInset + (model.shown.count > 1 ? Space.s7 : Space.s5))
                }
                .topScrollFade()
                .refreshable { await model.pull() }
                .tag(shown.key)
            }
        }
        #if os(iOS)
        // The system's dots sit in their own tinted strip and nearly vanish on the page, so they're drawn
        // here, on glass, with room under the last row. A paged view stops at the home indicator, cutting
        // the page off in a line, so it runs to the bottom edge and leaves that room itself.
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea(.container, edges: .bottom)
        .overlay(alignment: .bottom) {
            if model.shown.count > 1 { pageDots }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        #endif
    }

    private var pageDots: some View {
        let theme = Theme.current
        let current = model.current?.key
        return HStack(spacing: Space.s2) {
            ForEach(model.shown) { shown in
                Circle()
                    .fill(shown.key == current ? theme.accent.color : theme.textTertiary.color)
                    .frame(width: Space.s2, height: Space.s2)
            }
        }
        .padding(.horizontal, Space.s3)
        .frame(minHeight: Space.s5)
        .neumorphic(.subtle, in: Capsule())
        .padding(.bottom, Space.s1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Place \((model.shown.firstIndex { $0.key == current } ?? 0) + 1) of \(model.shown.count)")
    }

    @ViewBuilder
    private func page(_ shown: WeatherModel.Shown) -> some View {
        let theme = Theme.current
        let date = Date()
        let forecast = model.forecast(for: shown)
        let problem = shown.isHere || model.problemLine != WeatherModel.noLocationLine ? model.problemLine : nil
        let locationIsOff = shown.isHere && model.locationAccess == .denied
        VStack(alignment: .leading, spacing: Space.s4) {
            if let problem {
                let icon = problem.hasPrefix("You're offline") ? "wifi.slash" : "exclamationmark.arrow.triangle.2.circlepath"
                StateBanner(problem, systemImage: icon)
            }
            if locationIsOff {
                locationDenied
            }
            // The hero card names the place when a forecast is available.
            if let forecast {
                forecastBody(forecast, place: shown.name, isHere: shown.isHere, date: date)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if shown.isHere, shown.name != "Current location" {
                        Label("Current location", systemImage: "location.fill")
                            .font(Typeface.tileLabel)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text(shown.name)
                        .font(Typeface.display)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                }
                if problem == nil, !locationIsOff {
                    LoadingCard("Weather", status: "Getting the forecast")
                }
            }
        }
    }

    @ViewBuilder
    private func forecastBody(_ forecast: Forecast, place: String, isHere: Bool, date: Date) -> some View {
        let theme = Theme.current
        let units = model.units
        let today = forecast.today(at: date)
        // The canvas's hero card (2026-12-02): the place as a pill, the temperature large and light, then
        // the sky and the day's range.
        VStack(spacing: Space.s2) {
            Label {
                Text(place)
            } icon: {
                if isHere { Image(systemName: "location.fill") }
            }
            .font(Typeface.micro)
            .foregroundStyle(theme.textPrimary.color)
            .lineLimit(1)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s1)
            .frame(minHeight: Space.s5 + Space.s1)
            .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
            .accessibilityAddTraits(.isHeader)
            Text(units.temp(forecast.now.temperature))
                .font(Typeface.heroNumber)
                .monospacedDigit()
                .tracking(-Space.s1)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Label(forecast.now.condition.name, systemImage: forecast.now.condition.systemImage(isDaylight: forecast.now.isDaylight))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
            if let today {
                Text("H \(units.temp(today.high))  L \(units.temp(today.low)) · Feels like \(units.temp(forecast.now.feelsLike))")
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(.vertical, Space.s5)
        .padding(.horizontal, Space.s4)
        .frame(maxWidth: .infinity)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)

        NextHourCard(summary: NextHour.summary(of: forecast, at: date, units: units))

        ForEach(forecast.activeAlerts(at: date)) { alert in
            AlertCard(alert: alert) { openAlert = alert }
        }

        let quarters = forecast.minutes.filter { $0.start.addingTimeInterval(15 * 60) > date }
        if quarters.contains(where: { $0.precipitation > 0 }) {
            MinuteRainBars(minutes: Array(quarters.prefix(8)), zone: forecast.zone)
        }

        HourlyStrip(hours: forecast.hoursForStrip(at: date), zone: forecast.zone, units: units, now: date)

        let days = forecast.days(from: date)
        let range = (days.map(\.low).min() ?? 0)...(days.map(\.high).max() ?? 1)
        ForecastCard("10 days") {
            ForEach(days) { day in
                Button {
                    openDay = DayChoice(day: day, forecast: forecast, place: place)
                } label: {
                    DayRow(day: day, name: WeatherClock.day(day.date, in: forecast.zone, today: date), range: range, units: units)
                }
                .buttonStyle(SoftPress())
                .accessibilityHint("Shows the day's hours")
            }
        }

        details(forecast, today: today)

        footer(forecast)
    }

    private func details(_ forecast: Forecast, today: Forecast.Day?) -> some View {
        let units = model.units
        let now = forecast.now
        let columns = Array(repeating: GridItem(.flexible(), spacing: Space.s3), count: typeSize.isAccessibilitySize ? 1 : 3)
        return LazyVGrid(columns: columns, spacing: Space.s3) {
            DetailCard("Wind", units.wind(now.windSpeed, from: now.windDirection))
            DetailCard("Humidity", "\(Int(now.humidity.rounded()))%")
            if let sunset = today?.sunset {
                DetailCard("Sunset", WeatherClock.time(sunset, in: forecast.zone))
            }
            if let uv = now.uvIndex ?? today?.uvMax {
                DetailCard("UV index", "\(Int(uv.rounded()))", detail: Self.uvWords(uv))
            }
            if let air = forecast.air, let index = air.usIndex {
                DetailCard("Air quality", "\(index)", detail: air.category)
            }
            if let pollen = forecast.air?.topPollen {
                DetailCard("Pollen", pollen.level, detail: pollen.name)
            }
        }
    }

    static func uvWords(_ index: Double) -> String {
        switch index {
        case ..<3: "Low"
        case ..<6: "Moderate"
        case ..<8: "High"
        case ..<11: "Very high"
        default: "Extreme"
        }
    }

    private func footer(_ forecast: Forecast) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Label(model.privacyLine, systemImage: "lock")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s1) {
                Text(forecast.source == "Apple Weather" ? "\u{F8FF} Weather" : "Weather data by \(forecast.source)")
                Text("·")
                Button("Data sources") {
                    let url = forecast.source == OpenMeteoSource.sourceName
                        ? OpenMeteoSource().attributionURL
                        : model.service.source.attributionURL
                    openURL(url)
                }
                    .underline()
                    .buttonStyle(TextPress())
                if forecast.air != nil || !forecast.alerts.isEmpty {
                    Text("·")
                    Text(forecast.alerts.isEmpty ? "Air quality: Open-Meteo" : "Alerts: National Weather Service")
                }
            }
            .font(Typeface.micro)
            .foregroundStyle(theme.textSecondary.color)
            Text("Updated \(forecast.fetchedAt.ago())")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Empty, loading and denied

    private var emptyState: some View {
        let denied = model.locationAccess == .denied
        return EmptyCard(
            "Add a place to see its weather", systemImage: "cloud.sun",
            detail: denied
                ? "Location is off for Totality. You can still add places by name."
                : "Your location is asked for only while you use the app, rounded to about 1 km, and never saved."
        ) {
            VStack(spacing: Space.s2) {
                if !denied {
                    HeaderPill("Use my location", systemImage: "location", isProminent: true, expands: true) {
                        Task { await model.useMyLocation() }
                    }
                }
                HeaderPill("Search for a city", isProminent: denied, expands: true) { showsPlaces = true }
                if denied { settingsButton(isEmptyCard: true) }
            }
        }
    }

    private var locationDenied: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Text("Location is off for Totality, so this can't follow you.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: 0)
            settingsButton()
        }
    }

    @ViewBuilder
    private func settingsButton(isEmptyCard: Bool = false) -> some View {
        #if os(iOS)
        HeaderPill("Open Settings", systemImage: "gear", expands: isEmptyCard) {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        #endif
    }
}
