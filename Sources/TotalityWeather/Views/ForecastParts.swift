import SwiftUI
import TotalityCore
import TotalityUI

/// The pieces of a place's forecast, as on the approved canvas (artboard Main): the hourly strip, the
/// ten days with their range bars, and the small detail cards. Each is raised, never pressed in.

/// A raised card around a part of the forecast.
struct ForecastCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            if let title {
                // Small capitals, as every card label on the canvas ("NEXT HOURS").
                Text(title.uppercased())
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// One hour: the time, the sky, the temperature and the chance of rain or snow.
struct HourColumn: View {
    let hour: Forecast.Hour
    let label: String
    let units: WeatherUnits
    /// Whether any hour beside this one has a chance to show, so they all keep room for it.
    var hasChances = true

    var body: some View {
        let chance = Int(hour.chance.rounded())
        VStack(spacing: Space.s1 + Space.s1 / 2) {
            Text(label)
                .font(Typeface.tileLabel)
                .foregroundStyle(SkyTone.ink.color)
                .lineLimit(1)
                .fixedSize()
            Image(systemName: hour.condition.systemImage(isDaylight: hour.isDaylight))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(SkyTone.ink.color)
                .font(Typeface.callout)
                .frame(height: Space.s5)
            Text(units.temp(hour.temperature))
                // Light, as the canvas sets its hours.
                .font(Typeface.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(SkyTone.ink.color)
            if hasChances {
                Text(chance >= 10 ? "\(chance)%" : " ")
                    .font(Typeface.micro)
                    .monospacedDigit()
                    .foregroundStyle(SkyTone.ink.color)
            }
        }
        .frame(minWidth: Space.s7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(units.temp(hour.temperature)), \(hour.condition.name)\(chance >= 10 ? ", \(chance)% chance of rain or snow" : "")")
    }
}

/// The top of a place's page: its sky, name, temperature, what's coming and the hours, all over the drawing.
struct WeatherHero: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let forecast: Forecast
    let place: String
    let isHere: Bool
    let units: WeatherUnits
    let now: Date
    /// Offline, a source that didn't answer, or an old forecast's time.
    let status: String?
    let page: Int
    let pages: Int

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let scene = forecast.sky(at: now)
        words
            .padding(Space.s4)
            .frame(maxWidth: .infinity, minHeight: isLarge ? nil : Metric.weatherHero, alignment: .topLeading)
        .foregroundStyle(SkyTone.ink.color)
        .background {
            if isLarge {
                LinearGradient(colors: scene.sky.prefix(2).map(\.color), startPoint: .top, endPoint: .bottom)
            } else {
                ZStack {
                    // No snow cap: white snow would lie behind the sentence.
                    WeatherSky(scene, snowCap: false, discAcross: 0.8)
                    LinearGradient(stops: SkyTone.reading.map { Gradient.Stop(color: .black.opacity($0.opacity), location: $0.height) },
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private var words: some View {
        let hours = forecast.hoursForStrip(at: now)
        /// Keeps a long line clear of the sun or moon.
        let clear: CGFloat = typeSize.isAccessibilitySize ? 0 : Space.s8 * 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s2) {
                if isHere { Image(systemName: "location.fill").accessibilityLabel("Current location") }
                Text(place)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s2)
                if pages > 1 { dots }
            }
            .font(Typeface.headline)
            Text(units.temp(forecast.now.temperature))
                .font(Typeface.heroNumber)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Now \(units.temp(forecast.now.temperature))")
            // At the largest sizes the drawing is a band under the temperature, so it shows on the first screen.
            if typeSize.isAccessibilitySize {
                WeatherSky(forecast.sky(at: now))
                    .frame(height: Space.s8 * 3)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .padding(.bottom, Space.s3)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(NextHour.summary(of: forecast, at: now, units: units, compact: true).headline)
                    .font(Typeface.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(forecast.now.condition.name) · Feels like \(units.temp(forecast.now.feelsLike))")
                    .font(Typeface.caption)
                    .fixedSize(horizontal: false, vertical: true)
                if let status {
                    Text(status)
                        .font(Typeface.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Space.s1)
                }
            }
            .padding(.trailing, clear)
            Spacer(minLength: Space.s4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s3) {
                    ForEach(Array(hours.enumerated()), id: \.element.id) { index, hour in
                        HourColumn(hour: hour, label: index == 0 && hour.time <= now ? "Now" : WeatherClock.shortHour(hour.time, in: forecast.zone), units: units,
                                   hasChances: hours.contains { $0.chance >= 10 })
                    }
                }
            }
        }
    }

    private var dots: some View {
        HStack(spacing: Space.s1) {
            ForEach(0..<pages, id: \.self) { index in
                Capsule()
                    .fill(SkyTone.ink.color.opacity(index == page ? 1 : 0.5))
                    .frame(width: index == page ? Space.s5 : Space.s2, height: Space.s2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Place \(page + 1) of \(pages)")
    }
}

/// One day: its name, sky, low, a bar from low to high across the days' range, and high.
struct DayRow: View {
    let day: Forecast.Day
    let name: String
    let range: ClosedRange<Double>
    let units: WeatherUnits

    var body: some View {
        let theme = Theme.current
        let chance = Int(day.chance.rounded())
        HStack(spacing: Space.s3) {
            Text(name)
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: Space.s7 + Space.s4, alignment: .leading)
            VStack(spacing: 0) {
                Image(systemName: day.condition.systemImage())
                    .foregroundStyle(day.condition == .clear || day.condition == .mostlyClear ? theme.gold.color : theme.blue.color)
                    .font(Typeface.body).fixedIcon()
                if chance >= 10 {
                    Text("\(chance)%")
                        .font(Typeface.micro)
                        .monospacedDigit()
                        .foregroundStyle(theme.blue.color)
                        .fixedSize()
                }
            }
            .frame(width: Space.s6)
            Text(units.temp(day.low))
                .font(Typeface.callout)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize()
                .frame(minWidth: Space.s6, alignment: .trailing)
            RangeBar(low: day.low, high: day.high, range: range)
            Text(units.temp(day.high))
                .font(Typeface.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize()
                .frame(minWidth: Space.s6, alignment: .trailing)
        }
        .frame(minHeight: Metric.headerButton + Space.s3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(day.condition.name), high \(units.temp(day.high)), low \(units.temp(day.low))\(chance >= 10 ? ", \(chance)% chance of rain or snow" : "")")
    }
}

/// A flat track with the span from the day's low to its high, cool to warm.
struct RangeBar: View {
    let low: Double
    let high: Double
    let range: ClosedRange<Double>

    var body: some View {
        let theme = Theme.current
        GeometryReader { proxy in
            let span = max(range.upperBound - range.lowerBound, 1)
            let start = (low - range.lowerBound) / span
            let width = max((high - low) / span, 0.04)
            ZStack(alignment: .leading) {
                Capsule().fill(theme.highlight.color)
                Capsule().fill(LinearGradient(colors: [SkyTone.cool.color, SkyTone.warm.color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * width)
                    .offset(x: proxy.size.width * start)
            }
        }
        .frame(height: Space.s1 + Space.s1 / 2)
        .accessibilityHidden(true)
    }
}

/// The next two hours, a bar each five minutes.
struct RainCard: View {
    let bars: [Double]
    let isSnow: Bool

    var word: String { bars.contains { $0 >= NextHour.wetEnough } ? (isSnow ? "Snow" : "Rain") : "Dry" }

    var body: some View {
        let theme = Theme.current
        let most = max(bars.max() ?? 0, 2)
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Next two hours").foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: Space.s2)
                Text(word).foregroundStyle(theme.textPrimary.color)
            }
            .font(Typeface.tileLabel)
            HStack(alignment: .bottom, spacing: Space.s1) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, amount in
                    let wet = amount >= NextHour.wetEnough
                    Capsule()
                        .fill(wet ? theme.blue.color : theme.highlight.color)
                        .frame(height: wet ? max(Space.s2, Space.s7 * min(amount / most, 1)) : Space.s1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: Space.s7, alignment: .bottom)
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next two hours: \(word)")
    }
}

/// The small cards under the days, each opening its own lines.
enum WeatherMetric: String, CaseIterable, Identifiable {
    case wind, humidity, uv, sunset, air, pollen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wind: "Wind"
        case .humidity: "Humidity"
        case .uv: "UV"
        case .sunset: "Sunset"
        case .air: "Air"
        case .pollen: "Pollen"
        }
    }

    var systemImage: String {
        switch self {
        case .wind: "wind"
        case .humidity: "drop"
        case .uv: "sun.max"
        case .sunset: "sunset"
        case .air: "eye"
        case .pollen: "leaf"
        }
    }

    /// The card's figure and the words under it, or nil when the forecast doesn't know, so no card shows.
    func reading(_ forecast: Forecast, today: Forecast.Day?, units: WeatherUnits, at date: Date) -> (value: String, detail: String?)? {
        let now = forecast.now
        switch self {
        case .wind:
            return ("\(units.wind(now.windSpeed, from: nil))", now.windDirection.map { "From the \(Self.windFrom($0))" })
        case .humidity:
            return ("\(Int(now.humidity.rounded()))%", now.humidity < 50 ? "Dry" : now.humidity < 70 ? "Comfortable" : "Humid")
        case .uv:
            guard let uv = now.uvIndex ?? today?.uvMax else { return nil }
            return ("\(Int(uv.rounded()))", WeatherHomeView.uvWords(uv))
        case .sunset:
            guard let sunset = today?.sunset else { return nil }
            let hours = Int((sunset.timeIntervalSince(date) / 3600).rounded())
            return (WeatherClock.time(sunset, in: forecast.zone), hours >= 1 ? "In \(hours) hour\(hours == 1 ? "" : "s")" : nil)
        case .air:
            guard let air = forecast.air, let index = air.usIndex else { return nil }
            return ("\(index)", air.category)
        case .pollen:
            guard let air = forecast.air, !air.pollen.isEmpty else { return nil }
            guard let top = air.topPollen else { return ("None", nil) }
            return (top.level, top.name)
        }
    }

    static func windFrom(_ degrees: Double) -> String {
        let words = ["N": "north", "NE": "northeast", "E": "east", "SE": "southeast", "S": "south", "SW": "southwest", "W": "west", "NW": "northwest"]
        return words[WeatherUnits.compass(degrees)] ?? "north"
    }

    /// The lines its sheet shows: a day each where the forecast has them, what's in the air otherwise.
    func lines(_ forecast: Forecast, units: WeatherUnits, at date: Date) -> [(label: String, value: String)] {
        let days = forecast.days(from: date)
        func daily(_ value: (Forecast.Day) -> String?) -> [(label: String, value: String)] {
            days.compactMap { day in value(day).map { (WeatherClock.day(day.date, in: forecast.zone, today: date), $0) } }
        }
        let now = reading(forecast, today: forecast.today(at: date), units: units, at: date)
        let first = now.map { [(label: "Now", value: [$0.value, $0.detail].compactMap { $0 }.joined(separator: " · "))] } ?? []
        switch self {
        case .wind: return first + daily { $0.windMax.map { "Up to \(units.wind($0, from: nil))" } }
        case .humidity: return first + daily { $0.humidity.map { "\(Int($0.rounded()))%" } }
        case .uv: return first + daily { $0.uvMax.map { "\(Int($0.rounded())) · \(WeatherHomeView.uvWords($0))" } }
        case .sunset: return daily { $0.sunset.map { WeatherClock.time($0, in: forecast.zone) } }
        case .air:
            let particles = forecast.air?.pm25.map { [(label: "Fine particles (PM2.5)", value: "\(Int($0.rounded())) µg/m³")] } ?? []
            return first + particles + comingAir(forecast, at: date)
        case .pollen:
            let today = (forecast.air?.pollen ?? []).map { (label: $0.name, value: $0.grains > 0 ? $0.level : "None") }
            return today + comingAir(forecast, at: date)
        }
    }

    /// A line for each day after today that the air source gave a figure for.
    private func comingAir(_ forecast: Forecast, at date: Date) -> [(label: String, value: String)] {
        let calendar = forecast.calendar
        let today = calendar.startOfDay(for: date)
        return (forecast.air?.days ?? []).filter { calendar.startOfDay(for: $0.date) > today }.compactMap { day in
            let value: String?
            if self == .air {
                value = day.usIndex.map { index in
                    [String(index), AirQuality(usIndex: index, pm25: nil, pollen: []).category].compactMap { $0 }.joined(separator: " · ")
                }
            } else if day.pollen.isEmpty {
                value = nil
            } else {
                let top = day.pollen.filter { $0.grains > 0 }.max { $0.grains < $1.grains }
                value = top.map { "\($0.name) · \($0.level)" } ?? "None"
            }
            return value.map { (WeatherClock.day(day.date, in: forecast.zone, today: date), $0) }
        }
    }

    /// Air and pollen open only when there are coming days to show. The others always do.
    func opens(_ forecast: Forecast, at date: Date) -> Bool {
        self == .air || self == .pollen ? !comingAir(forecast, at: date).isEmpty : true
    }
}

/// A small card with one figure, such as Wind: 9 mph, from the northwest.
struct DetailCard: View {
    let title: String
    let value: String
    let detail: String?
    let systemImage: String

    init(_ title: String, _ value: String, detail: String? = nil, systemImage: String) {
        self.title = title
        self.value = value
        self.detail = detail
        self.systemImage = systemImage
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                Image(systemName: systemImage)
                    .foregroundStyle(theme.blue.color)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .font(Typeface.tileLabel)
            Text(value)
                .font(Typeface.statNumber)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail ?? " ")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A severe weather alert, in the danger colour, opening its details.
struct AlertCard: View {
    let alert: WeatherAlert
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            HStack(spacing: Space.s3) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.danger.color)
                VStack(alignment: .leading, spacing: 0) {
                    Text(alert.event)
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.danger.color)
                    Text(alert.headline)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityHint("Shows the alert")
    }
}
