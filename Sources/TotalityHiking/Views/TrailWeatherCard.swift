import SwiftUI
import TotalityCore
import TotalityUI

struct TrailWeatherCard: View {
    let trail: Trail
    let provider: any PlaceForecastProvider
    let now: @Sendable () -> Date
    @State private var weather: PlaceForecastState?
    @State private var check: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            switch weather {
            case .ready(let value):
                Text("\(value.day.place.uppercased()) · \(value.isCached ? "CACHED WEATHER" : "WEATHER")")
                    .font(Typeface.tileLabel)
                    .foregroundStyle(Theme.current.textSecondary.color)
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text("\(value.temperature)°").font(Typeface.number)
                    Text("\(value.currentConditions) · High \(value.day.high)° / Low \(value.day.low)°")
                        .font(Typeface.tileRow)
                }
                caption("From Weather · updated \(value.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))")
            case .stale(let value):
                let age = RelativeDateTimeFormatter().localizedString(for: value.updatedAt, relativeTo: now())
                caption("\(value.day.place) forecast was updated \(age). Check weather to refresh.")
                checkButton
            case .missing(let place):
                caption("No cached forecast for \(place).")
                checkButton
            case .outsideForecast(let place):
                caption("No forecast for \(place) today.")
                checkButton
            case .noMatch:
                caption("Weather isn’t available for this trail.")
            case .failed(let place):
                caption("Couldn’t check weather for \(place). Try again.")
                checkButton
            case nil:
                ProgressView("Checking trail weather…")
                    .font(Typeface.caption)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .task(id: trail.forecastLocation) { await loadCache() }
        .onDisappear { check?.cancel() }
        .onChange(of: trail.forecastLocation) { check?.cancel() }
    }

    private var checkButton: some View {
        HeaderPill("Check weather") {
            guard check == nil, let location = trail.forecastLocation else { return }
            weather = nil
            check = Task {
                defer { check = nil }
                let result = await provider.checkPlaceForecast(for: location, on: now(), in: .autoupdatingCurrent)
                if !Task.isCancelled { weather = result }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }

    private func loadCache() async {
        weather = nil
        guard let location = trail.forecastLocation else {
            weather = .noMatch
            return
        }
        let result = await provider.cachedPlaceForecast(for: location, on: now(), in: .autoupdatingCurrent)
        if !Task.isCancelled { weather = result }
    }
}
