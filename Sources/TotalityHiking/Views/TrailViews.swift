import SwiftUI
import TotalityCore
import TotalityUI

/// The drawn trail picture the front page, a trail and a finished hike open with.
struct TrailArt: View {
    var height: CGFloat = Space.s8 * 5

    var body: some View {
        SceneArt(SceneArt.trailName)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Big light figures with a word under each, side by side.
struct HikeFacts: View {
    struct Fact: Hashable {
        let value: String
        let label: String

        /// "6.8 mi" as the figure "6.8" over "miles".
        static func measure(_ formatted: String, label: String? = nil) -> Fact {
            let parts = formatted.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return Fact(value: formatted, label: label ?? "") }
            let words = ["mi": "miles", "km": "kilometers", "ft": "feet up", "m": "meters up"]
            return Fact(value: parts[0], label: label ?? words[parts[1]] ?? parts[1])
        }
    }

    let facts: [Fact]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // One row, its figures shrinking to fit; one above the other only at the largest sizes.
        if typeSize.isAccessibilitySize {
            VStack(spacing: Space.s3) {
                ForEach(facts, id: \.self) { figure($0) }
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .top, spacing: Space.s2) {
                ForEach(facts, id: \.self) { fact in
                    figure(fact).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func figure(_ fact: Fact) -> some View {
        VStack(spacing: Space.s1) {
            Text(fact.value)
                .font(Typeface.statNumber)
                .monospacedDigit()
                .foregroundStyle(Theme.current.textPrimary.color)
            Text(fact.label)
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
    }
}

extension Trail {
    /// Walking time there and back (a loop once), at 4.5 km an hour and an hour for every 600 m of climb.
    var walkingEstimate: (seconds: TimeInterval, isLoop: Bool) {
        let ends = lines.first?.first.flatMap { start in lines.last?.last.map { start.distance(to: $0) } }
        let isLoop = lines.count == 1 && metres > 500 && (ends ?? .infinity) < 100
        let walked = isLoop ? metres : metres * 2
        return (walked / 4_500 * 3_600 + (climb ?? 0) / 600 * 3_600, isLoop)
    }

    /// The route as a hike with no clock of its own, for a GPX file of the trail.
    var asRoute: Hike {
        let now = Date()
        return Hike(title: name, startedAt: now, endedAt: now, seconds: 0, segments: lines)
    }
}

/// One trail: its picture, its figures, the climb, the weather, keeping it offline, and Record.
struct TrailDetailView: View {
    let model: HikingModel
    let trailID: String
    let onClose: () -> Void
    let onStart: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?
    @State private var confirmsRemoval = false
    @State private var showsBoard = false
    @State private var exporting = false
    @State private var planning: TripTemplate?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let trail = model.trail(trailID) {
                    content(trail)
                        .padding(Space.s4)
                        .task { await model.lookUpProfile(trail) }
                } else {
                    HikingMessage(systemImage: "map", title: "This trail isn't here any more")
                        .padding(Space.s4)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let trail = model.trail(trailID) { bottomButtons(trail) }
            }
            .background(Backdrop())
            .chatShareSheet(item: $chatShare)
            .sheetHeader(model.trail(trailID)?.name ?? "Trail", close: "Back", onClose: onClose) {
                if let trail = model.trail(trailID) { headerButtons(trail) }
            }
            .confirmationDialog("Remove this trail from saved?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove from saved", role: .destructive) {
                    if let trail = model.trail(trailID) { Task { await model.forget(trail) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $exporting) {
                if let trail = model.trail(trailID) {
                    GPXExportView(model: model, hike: trail.asRoute, isTrail: true) { exporting = false }
                }
            }
            .sheet(item: $planning) { template in
                TripTemplateEditor(model: model, template: template) { planning = nil }
            }
            .sheet(isPresented: $showsBoard) {
                if let trail = model.trail(trailID) { TrailBoardView(model: model, trail: trail) { showsBoard = false } }
            }
        }
    }

    @ViewBuilder
    private func headerButtons(_ trail: Trail) -> some View {
        let saved = model.isSaved(trail)
        HeaderButton(saved ? "Remove from saved" : "Save for offline", systemImage: saved ? "bookmark.fill" : "bookmark") {
            if saved { confirmsRemoval = true } else { Task { await model.save(trail) } }
        }
        HeaderMenu("Share", systemImage: "square.and.arrow.up") {
            if chatSharePresenter != nil {
                Button("Send in a chat", systemImage: "bubble.left") { chatShare = trail.messageShare }
            }
            Button("Send the route as GPX", systemImage: "doc") { exporting = true }
            if let url = trail.sourceURL {
                Button("See it on OpenStreetMap", systemImage: "arrow.up.right.square") { openURL(url) }
            }
        }
    }

    private func bottomButtons(_ trail: Trail) -> some View {
        SideBySide {
            HeaderPill("Plan it", expands: true, primaryText: true) {
                planning = TripTemplate(trailID: trail.id, trailName: trail.name, trailMetres: trail.metres)
            }
            StartHikePill(model: model, title: "Record", expands: true) {
                model.startRecording(on: trail)
                onStart()
            }
            .disabled(model.recording != nil || model.recoverableRecording != nil)
        }
        .padding(Space.s4)
        .background(Backdrop())
    }

    @ViewBuilder
    private func content(_ trail: Trail) -> some View {
        let theme = Theme.current
        let units = model.units
        let estimate = trail.walkingEstimate
        VStack(alignment: .leading, spacing: Space.s4) {
            TrailArt()
            HikeFacts(facts: [
                .measure(units.distance(trail.metres)),
                trail.climb.map { .measure(units.climb($0)) } ?? HikeFacts.Fact(value: "–", label: "climb"),
                HikeFacts.Fact(value: HikeUnits.hoursMinutes(estimate.seconds), label: estimate.isLoop ? "hours, the loop" : "hours there and back"),
                HikeFacts.Fact(value: trail.difficulty.name, label: trail.surface?.replacingOccurrences(of: "_", with: " ") ?? trail.kind.lowercased()),
            ])
            HikingCard("Climb") {
                if let profile = trail.profile, profile.count > 1 {
                    ElevationProfile(heights: profile, units: units)
                    if let highest = trail.highest {
                        Text("High point \(units.height(highest)) · \(OpenMeteoElevation.credit)")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                } else {
                    Text(trail.isImported ? "No elevation in this file" : model.isSaved(trail) || model.nearbyState == .offline ? "No elevation yet. It's looked up when you're online." : "Looking up the elevation")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            rows(trail)
            RouteMap(lines: trail.lines, here: model.here)
                .frame(height: Space.s8 * 4)
            Text(trail.isImported ? "Map: Apple Maps · Route from a GPX file" : "Map: Apple Maps · \(OverpassTrails.credit)")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func rows(_ trail: Trail) -> some View {
        let theme = Theme.current
        let units = model.units
        let saved = model.isSaved(trail)
        return GlassGroup {
            VStack(alignment: .leading, spacing: 0) {
                if let provider = model.placeForecaster {
                    TrailWeatherCard(trail: trail, provider: provider, now: model.now)
                    Divider()
                }
                if saved {
                    SettingsRow("Kept offline", detail: "Route and details open with no signal", systemImage: "checkmark.circle", iconColor: theme.success.color, hasChevron: false)
                } else {
                    Button { Task { await model.save(trail) } } label: {
                        SettingsRow("Save for offline", systemImage: "arrow.down.circle", hasChevron: false)
                    }
                }
                Divider()
                Button { exporting = true } label: {
                    SettingsRow("Send the route as GPX", systemImage: "square.and.arrow.up")
                }
                if let climb = TimedClimb.of(trail), TimedClimb.boardRef(trail) != nil {
                    Divider()
                    Button { showsBoard = true } label: {
                        SettingsRow("Fastest up", detail: "Timed climb · Public · Not encrypted · \(units.distance(climb.metres)) · \(units.climb(climb.gain))",
                                    value: model.personalBest(on: trail).map(HikeUnits.clock), systemImage: "flag")
                    }
                }
            }
            .buttonStyle(SoftPress())
        }
    }
}

/// One trail in a list: its mark, name, figures and the weather already on this iPhone. Never asks for weather.
struct TrailRow: View {
    let model: HikingModel
    let trail: Trail
    var detail: String?
    var trailing: String?
    /// Set for a trail with a timed climb: a flag after the name, and its board from the long press.
    var board: (() -> Void)?
    let action: () -> Void
    @State private var weather: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let figures = detail ?? [units.distance(trail.metres), trail.climb.map(units.climb), weather, trail.difficulty.name]
            .compactMap { $0 }.joined(separator: " · ")
        Button(action: action) {
            // At the largest sizes everything goes under the icon, so names never break inside a word.
            let large = typeSize.isAccessibilitySize
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            layout {
                TileIconSquare("figure.hiking", color: theme.success.color, size: Metric.headerButton)
                VStack(alignment: .leading, spacing: Space.s1) {
                    (board == nil ? Text(trail.name)
                        : Text("\(trail.name) \(Text(Image(systemName: "flag")).accessibilityLabel("Timed climb"))"))
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(figures)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .multilineTextAlignment(.leading)
                if !large { Spacer(minLength: Space.s2) }
                if let trailing {
                    Text(trailing)
                        .font(Typeface.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(SoftPress())
        .accessibilityHint("Shows the trail")
        .contextMenu {
            if let board { Button("Timed climb", systemImage: "flag", action: board) }
        }
        .task(id: trail.id) {
            guard detail == nil, let provider = model.placeForecaster, let place = trail.forecastLocation else { return }
            if case .ready(let value) = await provider.cachedPlaceForecast(for: place, on: model.now(), in: .autoupdatingCurrent) {
                weather = "\(value.temperature)° and \(value.currentConditions.lowercased())"
            }
        }
    }
}
