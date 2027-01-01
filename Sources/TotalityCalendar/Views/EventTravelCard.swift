import SwiftUI
import TotalityCore
import TotalityUI

/// When the "Leave by" row shows: a timed event with a place, today, that hasn't started.
enum LeaveBy {
    static func applies(to start: Date, now: Date, in display: Calendar) -> Bool {
        start > now && display.isDate(start, inSameDayAs: now)
    }

    static func time(for start: Date, travel: TimeInterval) -> Date {
        start.addingTimeInterval(-travel)
    }

    static func away(_ travel: TimeInterval) -> String {
        let minutes = max(1, Int((travel / 60).rounded()))
        return minutes < 60 ? "\(minutes) minutes away" : "\(minutes / 60) hr \(minutes % 60) min away"
    }
}

extension LeaveBy {
    /// The travel row is there while it's asked, when there's an answer, and when a tap can still get one.
    static func showsTravel(leaving: Bool, asked: Bool, seconds: TimeInterval?, access: TravelAccess?) -> Bool {
        leaving && (!asked || seconds != nil || access == .ask || access == .refused)
    }

    static func showsWeather(forecastable: Bool, asked: Bool, found: Bool) -> Bool {
        forecastable && (!asked || found)
    }
}

/// Travel time and weather for an event's place. Each row holds its height only while it's being asked;
/// one with no answer fades and closes, so no blank card stays.
struct EventTravelCard: View {
    let occurrence: EventOccurrence
    let place: String
    let model: CalendarModel
    var travel: any TravelTiming = MapTravelTime.shared
    @State private var access: TravelAccess?
    @State private var seconds: TimeInterval?
    @State private var weather: HourForecast?
    @State private var askedWeather = false
    @State private var askedTravel = false
    @Environment(\.openURL) private var openURL

    private var leaving: Bool { LeaveBy.applies(to: occurrence.start, now: model.currentDate, in: model.display) }

    /// Forecasts reach about ten days.
    private var forecastable: Bool {
        model.hasPlaceForecasts && occurrence.start > model.currentDate
            && occurrence.start.timeIntervalSince(model.currentDate) < 10 * 86_400
    }

    var body: some View {
        let weather = self.weather ?? model.sampleWeather
        let seconds = self.seconds ?? model.sampleTravel
        let showsTravel = LeaveBy.showsTravel(leaving: leaving, asked: askedTravel, seconds: seconds, access: access)
        let showsWeather = model.sampleWeather != nil
            || LeaveBy.showsWeather(forecastable: forecastable, asked: askedWeather, found: weather != nil)
        if showsTravel || showsWeather {
            GlassGroup {
                if showsTravel { travelRow(seconds).transition(.opacity) }
                if showsWeather {
                    SettingsRow(weather?.words ?? " ", systemImage: weather?.systemImage ?? "cloud.sun", iconColor: Theme.current.gold.color, hasChevron: false)
                        .opacity(weather == nil ? 0 : 1)
                        .accessibilityHidden(weather == nil)
                        .transition(.opacity)
                }
            }
            .opacity(seconds != nil || access == .ask || access == .refused || weather != nil ? 1 : 0)
            .transition(.opacity)
            .task(id: place) {
                guard forecastable, model.sampleWeather == nil else { return }
                let found = await model.hourForecast(place: place, at: occurrence.start)
                guard !Task.isCancelled else { return }
                withMotion(Motion.smooth) { (self.weather, askedWeather) = (found, true) }
            }
            .task(id: place) {
                guard leaving, model.sampleTravel == nil else { return }
                access = travel.access
                let found = await travel.seconds(to: place)
                guard !Task.isCancelled else { return }
                withMotion(Motion.smooth) { (self.seconds, askedTravel) = (found, true) }
            }
        }
    }

    private func travelRow(_ seconds: TimeInterval?) -> some View {
        let known = seconds != nil
        let title = seconds.map {
            "Leave by \(model.written(LeaveBy.time(for: occurrence.start, travel: $0), Date.FormatStyle(date: .omitted, time: .shortened)))"
        } ?? "Leave by"
        let detail = seconds.map(LeaveBy.away) ?? (access == .allowed || access == nil ? " " : "Allow location")
        return Button {
            Task {
                if access == .ask {
                    access = await travel.requestAccess()
                    self.seconds = await travel.seconds(to: place)
                } else if access == .refused {
                    openSettings()
                } else if let url = MapTravelTime.directions(to: place) {
                    openURL(url)
                }
            }
        } label: {
            SettingsRow(title, detail: detail, systemImage: "car", iconColor: Theme.current.blue.color, hasChevron: false)
        }
        .buttonStyle(.plain)
        // With access and no answer the row stays blank: no error on the page.
        .opacity(known || access == .ask || access == .refused ? 1 : 0)
        .accessibilityHidden(!(known || access == .ask || access == .refused))
    }

    private func openSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        #endif
    }
}

