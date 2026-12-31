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

/// Travel time and weather for an event's place. Each row holds its height from the start and only fades
/// in, so nothing moves under a reader; one that can't be answered stays blank.
struct EventTravelCard: View {
    let occurrence: EventOccurrence
    let place: String
    let model: CalendarModel
    var travel: any TravelTiming = MapTravelTime.shared
    @State private var access: TravelAccess?
    @State private var seconds: TimeInterval?
    @State private var weather: HourForecast?
    @Environment(\.openURL) private var openURL

    private var leaving: Bool { LeaveBy.applies(to: occurrence.start, now: model.currentDate, in: model.display) }

    /// Forecasts reach about ten days.
    private var forecastable: Bool {
        model.hasPlaceForecasts && occurrence.start > model.currentDate
            && occurrence.start.timeIntervalSince(model.currentDate) < 10 * 86_400
    }

    var body: some View {
        if leaving || forecastable {
            GlassGroup {
                if leaving { travelRow }
                if forecastable {
                    SettingsRow(weather?.words ?? " ", systemImage: weather?.systemImage ?? "cloud.sun", hasChevron: false)
                        .opacity(weather == nil ? 0 : 1)
                        .accessibilityHidden(weather == nil)
                }
            }
            .opacity(leaving || weather != nil ? 1 : 0)
            .task(id: place) {
                if forecastable { weather = await model.hourForecast(place: place, at: occurrence.start) }
            }
            .task(id: place) {
                guard leaving else { return }
                access = travel.access
                seconds = await travel.seconds(to: place)
            }
        }
    }

    private var travelRow: some View {
        let known = seconds != nil
        let title = seconds.map {
            "Leave by \(model.written(LeaveBy.time(for: occurrence.start, travel: $0), Date.FormatStyle(date: .omitted, time: .shortened)))"
        } ?? "Leave by"
        let detail = seconds.map(LeaveBy.away) ?? (access == .allowed || access == nil ? " " : "Allow location")
        return Button {
            Task {
                if access == .ask {
                    access = await travel.requestAccess()
                    seconds = await travel.seconds(to: place)
                } else if access == .refused {
                    openSettings()
                } else if let url = MapTravelTime.directions(to: place) {
                    openURL(url)
                }
            }
        } label: {
            SettingsRow(title, detail: detail, systemImage: "car", hasChevron: false)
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

