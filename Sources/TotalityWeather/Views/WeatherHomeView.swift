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
    @State private var showsUnits = false
    @State private var openMetric: MetricChoice?
    @State private var openDay: DayChoice?
    @State private var openAlert: WeatherAlert?
    @Environment(\.isOffline) private var isOffline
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
        .edgeSwipeBack(onClose, closesModule: true)
        .onHomeShortcut(.addPlace, ready: model.phase == .ready) { showsPlaces = true }
        .task {
            if model.phase == .loading, model.debugState != "loading" { await model.load() }
            guard !Task.isCancelled else { return }
            openRequests()
            #if DEBUG
            openDebugPage()
            #endif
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
        .sheet(isPresented: $showsUnits) {
            AppUnitsSheet(defaults: model.defaults) { showsUnits = false }
                .onDisappear { model.reloadUnits() }
        }
        .sheet(item: $openMetric) { choice in
            MetricSheet(choice: choice, units: model.units) { openMetric = nil }
        }
        .sheet(item: $openDay) { choice in
            DaySheet(day: choice.day, forecast: choice.forecast, place: choice.place, units: model.units) { openDay = nil }
        }
        .sheet(item: $openAlert) { alert in
            AlertSheet(alert: alert) { openAlert = nil }
        }
    }

    #if DEBUG
    private func openDebugPage() {
        guard let page = model.debugPage, let shown = model.current, let forecast = model.forecast(for: shown) else { return }
        model.debugPage = nil
        switch page {
        case "places": showsPlaces = true
        case "units": showsUnits = true
        case "wx-alert": showsSettings = true
        case "alertwx": openAlert = forecast.alerts.first
        case "wday": openDay = forecast.days.dropFirst().first.map { DayChoice(day: $0, forecast: forecast, place: shown.name) }
        default: break
        }
    }
    #endif

    private func openRequests() {
        model.openRequested()
        if let alert = model.takeRequestedAlert() {
            openDay = nil
            openAlert = alert
        }
    }

    /// The front-page header: the big title at the left, Places and More at the right. Home is in the bar at
    /// the foot, and swiping from the left edge still goes back.
    private var header: some View {
        let ask = model.current.map { AIAskContext(id: $0.key, module: .weather) }
            ?? AIAskContext(module: .weather)
        return HStack(spacing: Space.s2) {
            ScreenTitle("Weather").lineLimit(1).minimumScaleFactor(0.7)
            if model.phase == .ready {
                HeaderButton("Places", systemImage: "list.bullet") { showsPlaces = true }
                HeaderMenu("More", systemImage: "ellipsis") {
                    AskTotalityMenuButton(context: ask)
                    Divider()
                    Button("Places", systemImage: "mappin") { showsPlaces = true }
                    Button("Units", systemImage: "gearshape") { showsUnits = true }
                    Button("Alert me", systemImage: "bell") { showsSettings = true }
                }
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
                PageShape(.detail)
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
                        .padding(.bottom, bottomInset + Space.s5)
                }
                .topScrollFade()
                .refreshable { await model.pull() }
                .tag(shown.key)
            }
        }
        #if os(iOS)
        // The dots are drawn on the sky card. A paged view stops at the home indicator, cutting the page off
        // in a line, so it runs to the bottom edge and leaves that room itself.
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea(.container, edges: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        #endif
    }

    @ViewBuilder
    private func page(_ shown: WeatherModel.Shown) -> some View {
        let theme = Theme.current
        let date = Date()
        let forecast = model.forecast(for: shown)
        let problem = shown.isHere || model.problemLine != WeatherModel.noLocationLine ? model.problemLine : nil
        let offline = isOffline || problem?.hasPrefix("You're offline") == true
        let couldNot = !offline && problem != nil && problem != WeatherModel.noLocationLine
        let locationIsOff = shown.isHere && model.locationAccess == .denied
        VStack(alignment: .leading, spacing: Space.s4) {
            if forecast != nil, offline {
                OfflineLine()
            } else if forecast != nil, couldNot {
                FailedRefreshCard(hasSaved: true) { Task { await model.pull() } }
            }
            if let problem, forecast == nil {
                let icon = problem.hasPrefix("You're offline") ? "wifi.slash" : "exclamationmark.arrow.triangle.2.circlepath"
                StateBanner(problem, systemImage: icon)
                if problem == WeatherModel.noLocationLine {
                    HeaderPill("Search for a city", expands: true) { showsPlaces = true }
                }
            }
            if locationIsOff {
                locationDenied
            }
            // The hero card names the place when a forecast is available.
            if let forecast {
                // The line or card above says what went wrong; the sky card says when a stale forecast is from.
                forecastBody(forecast, shown: shown, status: problem == WeatherModel.noLocationLine ? problem
                    : Self.oldLine(forecast, at: date) ?? (offline || couldNot ? Self.fromLine(forecast, at: date) : nil), date: date)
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
                    PageShape(.detail)
                }
            }
        }
    }

    @ViewBuilder
    private func forecastBody(_ forecast: Forecast, shown: WeatherModel.Shown, status: String?, date: Date) -> some View {
        let units = model.units
        let today = forecast.today(at: date)
        WeatherHero(
            forecast: forecast, place: shown.name, isHere: shown.isHere, units: units, now: date,
            status: status,
            page: model.shown.firstIndex { $0.key == shown.key } ?? 0, pages: model.shown.count
        )

        ForEach(forecast.activeAlerts(at: date)) { alert in
            AlertCard(alert: alert) { openAlert = alert }
        }

        let bars = forecast.rainBars(at: date)
        if !bars.isEmpty {
            RainCard(bars: bars, isSnow: NextHour.summary(of: forecast, at: date, units: units).isSnow)
        }

        let days = forecast.days(from: date)
        if !days.isEmpty {
            let range = (days.map(\.low).min() ?? 0)...(days.map(\.high).max() ?? 1)
            GlassGroup {
                VStack(spacing: 0) {
                    ForEach(days) { day in
                        Button {
                            openDay = DayChoice(day: day, forecast: forecast, place: shown.name)
                        } label: {
                            DayRow(day: day, name: WeatherClock.day(day.date, in: forecast.zone, today: date), range: range, units: units)
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityHint("Shows the day's hours")
                        if day.id != days.last?.id { Divider() }
                    }
                }
            }
        }

        details(forecast, today: today, at: date)

        footer(forecast, shown: shown)
    }

    /// A forecast over an hour old says when it's from.
    static func oldLine(_ forecast: Forecast, at date: Date) -> String? {
        guard date.timeIntervalSince(forecast.fetchedAt) > 3600 else { return nil }
        return fromLine(forecast, at: date)
    }

    static func fromLine(_ forecast: Forecast, at date: Date) -> String {
        let time = WeatherClock.time(forecast.fetchedAt, in: forecast.zone)
        let sameDay = forecast.calendar.isDate(forecast.fetchedAt, inSameDayAs: date)
        return "From \(sameDay ? time : "\(WeatherClock.day(forecast.fetchedAt, in: forecast.zone, today: date)) \(time)")"
    }

    private func details(_ forecast: Forecast, today: Forecast.Day?, at date: Date) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Space.s3, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: Space.s3) {
            ForEach(WeatherMetric.allCases) { metric in
                if let reading = metric.reading(forecast, today: today, units: model.units, at: date) {
                    let card = DetailCard(metric.title, reading.value, detail: reading.detail, systemImage: metric.systemImage)
                    if metric.opens(forecast, at: date) {
                        Button {
                            openMetric = MetricChoice(metric: metric, forecast: forecast, date: date)
                        } label: { card }
                        .buttonStyle(SoftPress())
                        .accessibilityHint("Shows the coming days")
                    } else {
                        card
                    }
                }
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

    private func footer(_ forecast: Forecast, shown: WeatherModel.Shown) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Label(model.privacyLine, systemImage: "lock")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            Text(forecast.source == "Apple Weather" ? "\u{F8FF} Weather. Open-Meteo steps in when it’s down." : "Weather data by \(forecast.source)")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s1) {
                Button("Data sources") {
                    let url = forecast.source == OpenMeteoSource.sourceName
                        ? OpenMeteoSource().attributionURL
                        : model.service.source.attributionURL
                    openURL(url)
                }
                    .underline()
                    .buttonStyle(TextPress())
                if let extras = model.extraCredits(forecast, for: shown) {
                    Text("·")
                    Text(extras).fixedSize(horizontal: false, vertical: true)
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
            "Where are you?", systemImage: "cloud.sun",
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
