import SwiftUI
import TotalityCore
import TotalityUI

/// The weather where and when a group event is, from what Weather already has on this device. An event whose
/// place isn't one of the person's saved places shows nothing, and only a tap ever asks for a forecast.
struct GroupEventWeather: View {
    let place: String
    let start: Date
    let end: Date
    let provider: any PlaceForecastProvider
    @State private var state: PlaceForecastState?
    @State private var hour: HourForecast?
    @State private var check: Task<Void, Never>?

    private var location: PlaceForecastLocation { .events([place]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch state {
            case .ready(let value):
                card(value)
            case .stale(let value):
                if end > .now { ask("\(value.day.place) forecast is out of date.") }
            case .missing(let name):
                if end > .now { ask("No cached forecast for \(name).") }
            case .failed(let name):
                if end > .now { ask("Couldn’t check weather for \(name).") }
            case .outsideForecast(let name):
                if end > .now { line("No forecast for \(name) on this date yet.").docsCard() }
            case .noMatch, nil:
                // Holds a place for the task while there's nothing to show.
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: [place, String(start.timeIntervalSince1970)]) { await load() }
        .onDisappear { check?.cancel() }
    }

    private func card(_ value: PlaceForecast) -> some View {
        let day = value.day
        let title = hour.map { "\($0.words) at \(place)" } ?? "\(day.conditions) at \(place)"
        var detail = "High \(day.high)° · Low \(day.low)°"
        if let change = day.change {
            detail += " · " + change
        } else if let chance = day.chance, chance >= 10 { detail += " · \(chance)% chance of rain or snow" }
        return HStack(spacing: Space.s3) {
            Image(systemName: hour?.systemImage ?? day.systemImage)
                .font(Typeface.title)
                .foregroundStyle(Theme.current.blue.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Typeface.headline)
                line(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .docsCard()
        .accessibilityElement(children: .combine)
    }

    private func ask(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            line(words)
            HeaderPill("Check weather") {
                guard check == nil else { return }
                state = nil
                check = Task {
                    defer { check = nil }
                    let result = await provider.checkPlaceForecast(for: location, on: start, in: .autoupdatingCurrent)
                    if !Task.isCancelled { state = result }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .docsCard()
    }

    private func line(_ words: String) -> some View {
        Text(words).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }

    private func load() async {
        let found = await provider.cachedPlaceForecast(for: location, on: start, in: .autoupdatingCurrent)
        let at = await provider.cachedHour(for: location, at: start)
        if !Task.isCancelled { (state, hour) = (found, at) }
    }
}
