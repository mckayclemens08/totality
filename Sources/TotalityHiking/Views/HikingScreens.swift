import SwiftUI
import TotalityCore
import TotalityUI

/// One trail: the route on the map, its figures, the elevation profile, and Save for offline.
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

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                if let trail = model.trail(trailID) {
                    content(trail)
                        .padding(Space.s4)
                        .task { await model.lookUpProfile(trail) }
                } else {
                    HikingMessage(systemImage: "map", title: "This trail isn't here any more", detail: "Pull down on Nearby for a fresh list.")
                }
            }
            .background(Backdrop())
            .chatShareSheet(item: $chatShare)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: onClose) }
            }
        }
    }

    @ViewBuilder
    private func content(_ trail: Trail) -> some View {
        let theme = Theme.current
        let units = model.units
        VStack(alignment: .leading, spacing: Space.s4) {
            ScreenTitle(trail.name, subtitle: [trail.kind, trail.surface?.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.joined(separator: " · "))
            if let provider = model.placeForecaster {
                TrailWeatherCard(trail: trail, provider: provider, now: model.now)
            }
            RouteMap(lines: trail.lines, here: model.here)
                .frame(height: Space.s8 * 4)
            Text(trail.isImported ? "Map: Apple Maps · Route from a GPX file" : "Map: Apple Maps · \(OverpassTrails.credit)")
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s3) {
                StatBox(value: units.distance(trail.metres), label: "Distance")
                StatBox(value: trail.climb.map(units.climb) ?? "–", label: "Climb")
                StatBox(value: trail.highest.map(units.height) ?? "–", label: "High point")
            }
            HikingCard("Elevation") {
                HStack {
                    Spacer()
                    DifficultyBadge(difficulty: trail.difficulty)
                }
                if let profile = trail.profile, profile.count > 1 {
                    ElevationProfile(heights: profile, units: units)
                    Text(OpenMeteoElevation.credit)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    Text(trail.isImported ? "No elevation in this file" : model.isSaved(trail) || model.nearbyState == .offline ? "No elevation yet. It's looked up when you're online." : "Looking up the elevation")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if let climb = TimedClimb.of(trail), TimedClimb.boardRef(trail) != nil {
                Button { showsBoard = true } label: {
                    HStack(spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("Fastest up").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                            Text("Timed climb · \(units.distance(climb.metres)) · \(units.climb(climb.gain))")
                                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: Space.s2)
                        if let best = model.personalBest(on: trail) {
                            Text(HikeUnits.clock(best)).font(Typeface.callout.monospacedDigit()).foregroundStyle(theme.textPrimary.color)
                        }
                        Image(systemName: "chevron.right").font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.textSecondary.color)
                    }
                    .itemCard()
                }
                .buttonStyle(SoftPress())
                .sheet(isPresented: $showsBoard) { TrailBoardView(model: model, trail: trail) { showsBoard = false } }
            }
            if model.isSaved(trail) {
                Label("Saved on this iPhone. The route and details open with no signal.", systemImage: "checkmark.circle.fill")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.success.color)
                Button("Remove from saved") { confirmsRemoval = true }
                    .font(Typeface.callout)
                    .foregroundStyle(theme.danger.color)
                    .confirmationDialog(
                        "Remove “\(trail.name)” from saved trails?",
                        isPresented: $confirmsRemoval,
                        titleVisibility: .visible
                    ) {
                        Button("Remove from saved", role: .destructive) { Task { await model.forget(trail) } }
                        Button("Cancel", role: .cancel) {}
                    }
            } else {
                Button {
                    Task { await model.save(trail) }
                } label: {
                    Label("Save for offline", systemImage: "arrow.down.circle")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity)
                        .padding(Space.s3)
                        .neumorphic(.raised, in: Capsule())
                }
                .buttonStyle(SoftPress())
            }
            Button {
                model.startRecording(on: trail)
                onStart()
            } label: {
                Text("Start this hike")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.accentOn.color)
                    .frame(maxWidth: .infinity)
                    .padding(Space.s4)
                    .background(Capsule().fill(theme.accent.color))
            }
            .buttonStyle(SoftPress())
            .disabled(model.recording != nil || model.locationAccess == .denied)
            if chatSharePresenter != nil {
                HeaderPill("Share to Messages…", systemImage: "bubble.left", expands: true) { chatShare = trail.messageShare }
            }
            if let url = trail.sourceURL {
                Button("See it on OpenStreetMap") { openURL(url) }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.accent.color)
            }
        }
    }
}

/// Recording: the time, the figures, and the line so far. Pause and Finish; Finish seals the hike.
struct RecordingView: View {
    let model: HikingModel
    let onClose: () -> Void
    @State private var confirmsDiscard = false
    @State private var isFinishing = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Space.s4 + Space.s1)
                .padding(.top, Space.s1)
            if isFinishing {
                ProgressView("Saving your hike…")
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .tint(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let recording = model.recording {
                ScrollView {
                    VStack(spacing: Metric.tileGap) {
                        route(recording)
                        stats(recording.track)
                        if recording.timer != nil, model.ranked?.enabled == true, let trail = recording.trail, TimedClimb.boardRef(trail) != nil {
                            Toggle(isOn: Binding(get: { model.recording?.includeOnBoards ?? false }, set: { model.setIncludeOnBoards($0) })) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text("Include on boards").font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                                    Text(recording.includeOnBoards ? "Your time goes on boards. Your route stays sealed on this iPhone." : "Off for this hike. You can still track your personal best.")
                                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                                }
                            }
                            .toggleStyle(GlassToggleStyle())
                            .itemCard()
                        }
                        actions(recording.track)
                        Text("Recording works without signal. Your hike is saved on this device when you finish.")
                            .font(Typeface.tileDetail)
                            .foregroundStyle(Theme.current.textSecondary.color)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Discard this hike", role: .destructive) { confirmsDiscard = true }
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.danger.color)
                            .frame(minHeight: Metric.headerButton)
                    }
                    .padding(.horizontal, Space.s4 + Space.s1)
                    .padding(.top, Metric.tileGap)
                    .padding(.bottom, Space.s5)
                }
            } else {
                HikingMessage(systemImage: "figure.hiking", title: "No hike in progress", detail: "Go back to Hiking and tap Record to start.")
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Backdrop())
        .confirmationDialog("Discard this hike?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                model.discard()
                onClose()
            }
        } message: {
            Text("The track recorded so far will be lost.")
        }
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back to Hiking", systemImage: "chevron.left", action: onClose)
            Group {
                if let recording = model.recording, !isFinishing {
                    let status = recording.track.isPaused ? "Paused" : "Recording"
                    GlassChip("\(status) · \(recording.title)", showsStatusDot: true)
                        .accessibilityLabel("\(status), \(recording.title)")
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: Metric.headerButton)
                .frame(width: Metric.headerButton)
        }
    }

    private func route(_ recording: HikingModel.Recording) -> some View {
        let track = recording.track
        return VStack(spacing: Space.s2) {
            RouteMap(
                lines: (recording.trail?.lines ?? []) + track.kept,
                here: track.lastFix, followsHere: true, cornerRadius: Radius.tile
            )
            .frame(height: Space.s8 * 4 + Space.s7)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let locationIsOff = model.locationAccess == .denied
                VStack(spacing: Space.s1) {
                    if locationIsOff {
                        mapCaption("Location access is off. Allow it for Totality in Settings to record your route.")
                    } else if track.lastFix == nil, !track.isPaused {
                        mapCaption("Waiting for your location…")
                    }
                    if let height = track.lastFix?.elevation {
                        let label = locationIsOff ? "Last known altitude" : "Altitude"
                        mapCaption("\(label) \(model.units.height(height))")
                    }
                }
            }
        }
    }

    private func mapCaption(_ message: String) -> some View {
        Text(message)
            .font(Typeface.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.current.textSecondary.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stats(_ track: TrackBuilder) -> some View {
        let units = model.units
        let metres = track.metres
        let pace = units.pace(seconds: track.movingSeconds, metres: metres)
        let paceValue = pace == "–" ? Text("\(Text("No pace yet").font(Typeface.tileRow))") : measurement(pace)
        return Grid(horizontalSpacing: Space.s3, verticalSpacing: Space.s3) {
            GridRow {
                StatTile("Distance", compactValue: measurement(units.distance(metres)), emphasized: true)
                StatTile("Time", compactValue: Text(HikeUnits.duration(track.movingSeconds)), emphasized: true)
            }
            GridRow {
                StatTile("Climbed", compactValue: measurement(units.height(track.climb)))
                StatTile("Pace", compactValue: paceValue)
            }
        }
    }

    private func measurement(_ formatted: String) -> Text {
        guard let separator = formatted.lastIndex(of: " ") else { return Text(formatted) }
        let number = formatted[..<separator]
        let unit = formatted[formatted.index(after: separator)...]
        return Text("\(Text(number)) \(Text(unit).font(Typeface.tileRow))")
    }

    private func actions(_ track: TrackBuilder) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            Button {
                if track.isPaused { model.resume() } else { model.pause() }
            } label: {
                actionLabel(track.isPaused ? "Resume" : "Pause")
                    .foregroundStyle(theme.accentOn.color)
                    .background(theme.accent.color, in: Capsule())
            }
            Button {
                isFinishing = true
                Task {
                    await model.finish()
                    onClose()
                }
            } label: {
                actionLabel("Finish")
                    .foregroundStyle(theme.textPrimary.color)
                    .neumorphic(.raised, in: Capsule())
            }
        }
        .buttonStyle(SoftPress())
    }

    private func actionLabel(_ title: String) -> some View {
        Text(title)
            .font(Typeface.callout)
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton + Space.s2)
            .contentShape(Capsule())
    }
}

/// One recorded hike: its line, its figures, Share to Social, Rename and Delete.
struct HikeDetailView: View {
    let model: HikingModel
    let hike: Hike
    let onClose: () -> Void
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var exporting = false
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let current = model.hikes.first { $0.id == hike.id } ?? hike
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    ScreenTitle(current.title, subtitle: current.startedAt.formatted(date: .complete, time: .shortened))
                    RouteMap(lines: current.segments)
                        .frame(height: Space.s8 * 4)
                    HStack(spacing: Space.s3) {
                        StatBox(value: units.distance(current.metres), label: "Distance")
                        StatBox(value: units.climb(current.climb), label: "Climb")
                        StatBox(value: HikeUnits.shortDuration(current.seconds), label: "Moving")
                    }
                    HStack(spacing: Space.s3) {
                        StatBox(value: units.pace(seconds: current.seconds, metres: current.metres), label: "Pace")
                        StatBox(value: current.highest.map(units.height) ?? "–", label: "High point")
                    }
                    let heights = current.points.compactMap(\.elevation)
                    if heights.count > 1 {
                        HikingCard("Elevation") { ElevationProfile(heights: GeoLine.sampled(current.points, count: 120).compactMap(\.elevation), units: units) }
                    }
                    if let time = current.boardTime { BoardTimeCard(time: time) }
                    Label(current.boardTime?.status == .sent ? "Sealed on this iPhone with your key. Only its climb time was sent to boards." : "Sealed on this iPhone with your key. It isn't uploaded.", systemImage: "lock.fill")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if model.onShare != nil {
                        Button {
                            model.share(current, image: ShareCard.jpeg(current, units: units, trim: model.shareTrim))
                            onClose()
                        } label: {
                            Label("Share to Social", systemImage: "square.and.arrow.up")
                                .font(Typeface.headline)
                                .foregroundStyle(theme.accentOn.color)
                                .frame(maxWidth: .infinity)
                                .padding(Space.s4)
                                .background(Capsule().fill(theme.accent.color))
                        }
                        .buttonStyle(SoftPress())
                        Text("Opens a post for you to check first. The picture leaves off the first and last \(units.distance(model.shareTrim)), so it doesn't show where you started.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    if chatSharePresenter != nil, model.hikes.contains(where: { $0.id == current.id }) {
                        HeaderPill("Share to Messages…", systemImage: "bubble.left", expands: true) {
                            chatShare = current.messageShare(units: units)
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: onClose) }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Rename", systemImage: "pencil") {
                            newTitle = current.title
                            renaming = true
                        }
                        Button("Export GPX", systemImage: "square.and.arrow.up") { exporting = true }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            model.delete(current)
                            onClose()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                }
            }
            .sheet(isPresented: $exporting) {
                GPXExportView(model: model, hike: current) { exporting = false }
            }
            .chatShareSheet(item: $chatShare)
            .alert("Rename hike", isPresented: $renaming) {
                TextField("Name", text: $newTitle)
                Button("Rename") { Task { await model.rename(current, to: newTitle) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}
