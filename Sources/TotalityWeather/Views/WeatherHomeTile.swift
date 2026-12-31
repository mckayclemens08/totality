import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Weather's medium sky Home card (HOME-17).
public struct WeatherHomeCopy: Codable, Equatable, Sendable {
    public struct Hour: Codable, Equatable, Sendable, Identifiable {
        public var id: String { "\(label)-\(symbol)-\(temp)" }
        public let label: String
        public let symbol: String
        public let temp: String

        public init(label: String, symbol: String, temp: String) {
            self.label = label
            self.symbol = symbol
            self.temp = temp
        }
    }

    public let skyName: String
    public let headline: String
    public let temperature: String
    public let placeName: String
    public let hours: [Hour]

    public init(skyName: String, headline: String, temperature: String, placeName: String, hours: [Hour]) {
        self.skyName = skyName
        self.headline = headline
        self.temperature = temperature
        self.placeName = placeName
        self.hours = hours
    }
}

/// Shared medium sky card used by both live `WeatherHomeTile` and saved `SavedWeatherHomeTile`.
struct WeatherSkyCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let copy: WeatherHomeCopy

    var body: some View {
        ZStack {
            WeatherSky(SkyScene(skyName: copy.skyName), snowCap: !typeSize.isAccessibilitySize)
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.28), location: 0),
                    .init(color: Color.black.opacity(0.0), location: 0.4),
                    .init(color: Color.black.opacity(0.32), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? Space.s2 : 6) {
                if typeSize.isAccessibilitySize {
                    TileHeader("Weather", systemImage: "cloud.sun", onPhoto: true)
                    Text(copy.headline)
                        .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(copy.temperature)
                        .font(.custom("Geist", size: 56, relativeTo: .largeTitle).weight(.light))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                    Text(copy.placeName)
                        .font(.custom("Geist", size: 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.s2)
                    let columns = [GridItem(.flexible(), spacing: Space.s2), GridItem(.flexible(), spacing: Space.s2), GridItem(.flexible(), spacing: Space.s2)]
                    LazyVGrid(columns: columns, spacing: Space.s3) {
                        ForEach(Array(copy.hours.enumerated()), id: \.offset) { _, hour in
                            VStack(spacing: 4) {
                                Text(hour.label)
                                    .font(.custom("Geist", size: 12, relativeTo: .caption).weight(.medium))
                                    .lineLimit(1)
                                    .fixedSize()
                                Image(systemName: hour.symbol)
                                    .font(Typeface.callout.weight(.medium))
                                    .frame(height: 20)
                                Text(hour.temp)
                                    .font(.custom("Geist", size: 13, relativeTo: .footnote).weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        TileHeader("Weather", systemImage: "cloud.sun", onPhoto: true)
                        Text(copy.headline)
                            .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    HStack(alignment: .top, spacing: Space.s2) {
                        Text(copy.temperature)
                            .font(.custom("Geist", size: 64, relativeTo: .largeTitle).weight(.light))
                            .tracking(-1.9)
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 0)
                        Text(copy.placeName)
                            .font(.custom("Geist", size: 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .lineLimit(1)
                            .padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        ForEach(Array(copy.hours.enumerated()), id: \.offset) { _, hour in
                            VStack(spacing: 5) {
                                Text(hour.label)
                                    .font(.custom("Geist", size: 12, relativeTo: .caption).weight(.medium))
                                    .lineLimit(1)
                                    .fixedSize()
                                Image(systemName: hour.symbol)
                                    .font(Typeface.callout.weight(.medium))
                                    .frame(height: 18)
                                Text(hour.temp)
                                    .font(.custom("Geist", size: 13, relativeTo: .footnote).weight(.semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .combine)
    }
}

/// Saved Weather Home tile rendering the exact live sky card while live weather loads.
public struct SavedWeatherHomeTile: View {
    private let copy: WeatherHomeCopy

    public init(copy: WeatherHomeCopy) {
        self.copy = copy
    }

    public var body: some View {
        WeatherSkyCard(copy: copy)
    }
}

extension WeatherModel {
    public var homeCopy: WeatherHomeCopy? {
        guard let shown = current, let forecast = forecast(for: shown) else { return nil }
        let date = now()
        let hours = forecast.homeHours(at: date).enumerated().map { index, hour in
            WeatherHomeCopy.Hour(
                label: index == 0 ? "Now" : WeatherClock.shortHour(hour.time, in: forecast.zone),
                symbol: hour.condition.systemImage(isDaylight: hour.isDaylight),
                temp: units.temp(hour.temperature)
            )
        }
        return WeatherHomeCopy(
            skyName: WeatherHomeTile.skyName(for: forecast.now.condition, isDaylight: forecast.now.isDaylight),
            headline: NextHour.summary(of: forecast, at: date, units: units, compact: true).headline,
            temperature: units.temp(forecast.now.temperature),
            placeName: shown.name,
            hours: hours
        )
    }
}

/// Weather's home tile at each size (issue 203, section 6, after issue 127's rule). Small is a glance:
/// where, the temperature, the sky, high and low, and the next-hour line. Medium lists the places with
/// their temperatures. Large has the next six hours, the next three days, and chips to switch place.
public struct WeatherHomeTile: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private let model: WeatherModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    public init(model: WeatherModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        Group {
            if let shown = model.current, let forecast = model.forecast(for: shown) {
                switch size {
                case .small: small(shown, forecast).tilePadding()
                case .medium: skyCard(shown, forecast)
                case .large: large(shown, forecast).tilePadding()
                }
            } else {
                quiet.tilePadding()
            }
        }
    }

    private var quiet: some View {
        TileQuiet("Weather", line: model.isEmpty ? "Add a place to see its weather" : model.problemLine ?? "Getting the forecast")
    }

    private func open(_ shown: WeatherModel.Shown) {
        model.selected = shown.key
        onOpen()
    }

    // MARK: Small

    private func small(_ shown: WeatherModel.Shown, _ forecast: Forecast) -> some View {
        let theme = Theme.current
        let units = model.units
        let today = forecast.today(at: model.now())
        return VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader(shown.name, systemImage: shown.isHere ? "location.fill" : "cloud.sun")
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(units.temp(forecast.now.temperature))
                    .font(Typeface.display)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                Image(systemName: forecast.now.condition.systemImage(isDaylight: forecast.now.isDaylight))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.accent.color)
            }
            Text(forecast.now.condition.name)
                .font(Typeface.tileLabel)
                .foregroundStyle(theme.textPrimary.color)
            if let today {
                Text("H \(units.temp(today.high))  L \(units.temp(today.low))")
                    .font(Typeface.tileDetail)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Text(NextHour.summary(of: forecast, at: model.now(), units: units).headline)
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.accent.color)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Medium — full-width drawn sky (approved mockup, 2026-12-26: 252pt, 64pt light temp, 6 hourly columns)

    private func skyCard(_ shown: WeatherModel.Shown, _ forecast: Forecast) -> some View {
        let now = model.now()
        let hours = forecast.homeHours(at: now).enumerated().map { index, hour in
            WeatherHomeCopy.Hour(
                label: index == 0 ? "Now" : WeatherClock.shortHour(hour.time, in: forecast.zone),
                symbol: hour.condition.systemImage(isDaylight: hour.isDaylight),
                temp: model.units.temp(hour.temperature)
            )
        }
        return WeatherSkyCard(
            copy: WeatherHomeCopy(
                skyName: Self.skyName(for: forecast.now.condition, isDaylight: forecast.now.isDaylight),
                headline: NextHour.summary(of: forecast, at: now, units: model.units, compact: true).headline,
                temperature: model.units.temp(forecast.now.temperature),
                placeName: shown.name,
                hours: hours
            )
        )
    }

    static func skyName(for condition: WeatherCondition, isDaylight: Bool) -> String {
        switch condition {
        case .thunderstorm: "sky-thunder"
        case .snow, .heavySnow: "sky-snow"
        case .drizzle, .rain, .heavyRain, .freezingRain, .sleet: "sky-rain"
        case .fog: "sky-fog"
        case .cloudy: isDaylight ? "sky-cloud" : "sky-night-cloud"
        case .partlyCloudy: isDaylight ? "sky-partly" : "sky-night-partly"
        case .clear, .mostlyClear: isDaylight ? "sky-sun" : "sky-night"
        }
    }

    // MARK: Large

    private func large(_ shown: WeatherModel.Shown, _ forecast: Forecast) -> some View {
        let theme = Theme.current
        let units = model.units
        let date = model.now()
        let hours = forecast.hours(from: date, count: 6)
        let days = Array(forecast.days(from: date).prefix(3))
        let range = (days.map(\.low).min() ?? 0)...(days.map(\.high).max() ?? 1)
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                TileHeader(shown.name, systemImage: shown.isHere ? "location.fill" : "cloud.sun")
                Text(units.temp(forecast.now.temperature))
                    .font(Typeface.title)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
            }
            Text(NextHour.summary(of: forecast, at: date, units: units).headline)
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.accent.color)
                .lineLimit(1)
            HStack(spacing: 0) {
                ForEach(Array(hours.enumerated()), id: \.element.id) { index, hour in
                    HourColumn(hour: hour, label: index == 0 && hour.time <= date ? "Now" : WeatherClock.hour(hour.time, in: forecast.zone), units: units)
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: 0) {
                ForEach(days) { day in
                    DayRow(day: day, name: WeatherClock.day(day.date, in: forecast.zone, today: date), range: range, units: units)
                }
            }
            Spacer(minLength: 0)
            if model.shown.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(model.shown) { place in
                            Text(place.name)
                                .font(Typeface.micro)
                                .foregroundStyle(place.key == shown.key ? theme.accent.color : theme.textSecondary.color)
                                .padding(.horizontal, Space.s3)
                                .padding(.vertical, Space.s1 + Space.s1 / 2)
                                .toggleSurface(place.key == shown.key, in: Capsule())
                                .tileLink("Show \(place.name)") {
                                    withMotion(Motion.snappy) { model.selected = place.key }
                                }
                        }
                    }
                    .padding(Space.s1)
                }
            }
        }
    }
}
