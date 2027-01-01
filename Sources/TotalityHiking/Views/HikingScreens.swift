import SwiftUI
import TotalityCore
import TotalityUI

/// Recording: the time, the figures, and the line so far. Pause and Finish; Finish seals the hike.
struct RecordingView: View {
    let model: HikingModel
    let onClose: () -> Void
    var onFinished: (Hike) -> Void = { _ in }
    @State private var confirmsDiscard = false
    @State private var confirmsFinish = false
    @State private var isFinishing = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s1)
            if isFinishing {
                ProgressView("Saving your hike…")
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .tint(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let recording = model.recording {
                ScrollView {
                    VStack(spacing: Space.s4) {
                        route(recording)
                        stats(recording.track)
                        status(recording.track)
                        if recording.timer != nil, model.ranked?.enabled == true, let trail = recording.trail, TimedClimb.boardRef(trail) != nil {
                            Toggle(isOn: Binding(get: { model.recording?.includeOnBoards ?? false }, set: { model.setIncludeOnBoards($0) })) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text("Include on boards").font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                                    Text(recording.includeOnBoards ? "Boards get \(HikingModel.boardSends). Your route stays encrypted." : "Off for this hike. You can still track your personal best.")
                                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                                }
                            }
                            .toggleStyle(GlassToggleStyle())
                            .itemCard()
                        }
                    }
                    .padding(Space.s4)
                }
                actions(recording.track)
                    .padding(Space.s4)
            } else {
                HikingMessage(systemImage: "figure.hiking", title: "No hike in progress")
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
        .confirmationDialog("Finish this hike?", isPresented: $confirmsFinish, titleVisibility: .visible) {
            Button("Finish") {
                isFinishing = true
                Task {
                    let hike = await model.finish()
                    onClose()
                    if let hike { onFinished(hike) }
                }
            }
            Button("Keep recording", role: .cancel) {}
        }
        .fullSheet()
    }

    private var header: some View {
        ModuleHeader(model.recording?.title ?? "Recording", backTitle: "Hiking", onBack: onClose) {
            if model.recording != nil, !isFinishing {
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Discard this hike", systemImage: "trash", role: .destructive) { confirmsDiscard = true }
                }
            }
        }
    }

    @ViewBuilder
    private func route(_ recording: HikingModel.Recording) -> some View {
        let lines = (recording.trail?.lines ?? []) + recording.track.kept
        if lines.isEmpty, recording.track.lastFix == nil {
            TrailArt(height: Space.s8 * 6)
        } else {
            RouteMap(lines: lines, here: recording.track.lastFix, followsHere: true, cornerRadius: Radius.lg)
                .frame(height: Space.s8 * 6)
        }
    }

    private func stats(_ track: TrackBuilder) -> some View {
        let units = model.units
        return HikeFacts(facts: [
            .measure(units.distance(track.metres)),
            HikeFacts.Fact(value: HikeUnits.duration(track.movingSeconds), label: "walking"),
            .measure(units.height(track.climb), label: units.metric ? "meters up" : "feet up"),
        ])
    }

    /// Says plainly what GPS is doing, checked every second so a lost signal shows without a new fix.
    private func status(_ track: TrackBuilder) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let units = model.units
            let pace = units.pace(seconds: track.movingSeconds, metres: track.metres)
            let height = track.lastFix?.elevation.map { "Altitude \(units.height($0))" }
            VStack(spacing: Space.s2) {
                if let unsaved = model.saveWarning {
                    Label(unsaved, systemImage: "exclamationmark.triangle.fill")
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.danger.color)
                }
                if let warning = Self.warning(track, locationOff: model.locationAccess == .denied, now: model.now()) {
                    Label(warning, systemImage: "location.slash")
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.danger.color)
                }
                caption([track.isPaused ? "Paused" : nil, pace == "–" ? nil : "Pace \(pace)", height].compactMap { $0 }.joined(separator: " · "))
                if model.saveWarning == nil { caption("Saved as you walk. No signal needed.") }
            }
            .multilineTextAlignment(.center)
        }
    }

    static func warning(_ track: TrackBuilder, locationOff: Bool, now: Date) -> String? {
        if locationOff { return "Location access is off. Allow it for Totality in Settings to record your route." }
        if track.isPaused { return nil }
        guard let last = track.lastFixAt else { return "Waiting for your location…" }
        return now.timeIntervalSince(last) > HikingModel.signalLostAfter ? "GPS signal lost. Your route so far is kept." : nil
    }

    private func caption(_ message: String) -> some View {
        Text(message)
            .font(Typeface.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.current.textSecondary.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func actions(_ track: TrackBuilder) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            Button {
                if track.isPaused { model.resume() } else { model.pause() }
            } label: {
                actionLabel(track.isPaused ? "Resume" : "Pause", systemImage: track.isPaused ? "play.fill" : "pause.fill")
                    .foregroundStyle(theme.textPrimary.color)
                    .neumorphic(.raised, in: Capsule())
            }
            Button {
                confirmsFinish = true
            } label: {
                actionLabel("Finish")
                    .foregroundStyle(theme.accentOn.color)
                    .background(theme.accent.color, in: Capsule())
            }
        }
        .buttonStyle(SoftPress())
    }

    private func actionLabel(_ title: String, systemImage: String? = nil) -> some View {
        HStack(spacing: Space.s2) {
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(title)
        }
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
    @State private var planning: TripTemplate?
    @State private var isInHealth = false

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let current = model.hikes.first { $0.id == hike.id } ?? hike
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(current.startedAt.formatted(.dateTime.month(.wide).day().hour().minute()))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity)
                    TrailArt(height: Space.s8 * 3)
                    HikeFacts(facts: [
                        .measure(units.distance(current.metres)),
                        .measure(units.climb(current.climb).replacingOccurrences(of: " climb", with: "")),
                        HikeFacts.Fact(value: HikeUnits.hoursMinutes(current.seconds), label: "hours walking"),
                        .measure(units.pace(seconds: current.seconds, metres: current.metres), label: units.metric ? "pace /km" : "pace /mi"),
                    ])
                    if model.onShare != nil || model.onHikesChanged != nil {
                        GlassGroup {
                            VStack(spacing: 0) {
                                if model.onShare != nil {
                                    Button { post(current) } label: {
                                        SettingsRow("Post it", detail: "Shares a drawing, never your exact track", systemImage: "heart", iconColor: theme.clay.color)
                                    }
                                    .buttonStyle(SoftPress())
                                }
                                if model.onShare != nil, model.onHikesChanged != nil { Divider() }
                                if model.onHikesChanged != nil {
                                    SettingsRow("Counted in Health", detail: isInHealth ? "In Apple Health" : nil,
                                                systemImage: "chart.bar", iconColor: theme.teal.color, hasChevron: false)
                                }
                            }
                        }
                        if model.onShare != nil, !HikingModel.sharedRoute(of: current, trim: model.shareTrim).isEmpty {
                            Text("The picture leaves off the first and last \(units.distance(model.shareTrim)), so it doesn't show where you started.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    HeaderPill("Plan again", expands: true) {
                        planning = .again(current, trailName: current.trailID.flatMap { model.trail($0)?.name }, earlier: model.templates)
                    }
                    if let time = current.boardTime { BoardTimeCard(time: time) }
                    RouteMap(lines: current.segments)
                        .frame(height: Space.s8 * 4)
                    let heights = current.points.compactMap(\.elevation)
                    if heights.count > 1 {
                        HikingCard("Elevation") {
                            ElevationProfile(heights: GeoLine.sampled(current.points, count: 120).compactMap(\.elevation), units: units)
                            if let highest = current.highest {
                                Text("High point \(units.height(highest))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                        }
                    }
                    Label(
                        current.boardTime?.status == .sent
                            ? "Your hike is end-to-end encrypted and synced across your devices. Boards got \(HikingModel.boardSends), not encrypted."
                            : "End-to-end encrypted with your key and synced across your devices.",
                        systemImage: "lock.fill"
                    )
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .task { isInHealth = await model.isInHealth?(hike.id.uuidString) ?? false }
            .background(Backdrop())
            .sheetHeader(current.title, close: "Back", onClose: onClose) {
                if model.onShare != nil || chatSharePresenter != nil {
                    HeaderMenu("Share", systemImage: "square.and.arrow.up") {
                        if model.onShare != nil {
                            Button(ShareWords.social, systemImage: "person.2") { post(current) }
                        }
                        if chatSharePresenter != nil, model.hikes.contains(where: { $0.id == current.id }) {
                            Button("Send in a chat", systemImage: "bubble.left") { chatShare = current.messageShare(units: units) }
                        }
                    }
                }
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Rename", systemImage: "pencil") {
                        newTitle = current.title
                        renaming = true
                    }
                    Button("Send GPX", systemImage: "square.and.arrow.up") { exporting = true }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        model.delete(current)
                        onClose()
                    }
                }
            }
            .sheet(isPresented: $exporting) {
                GPXExportView(model: model, hike: current) { exporting = false }
            }
            .chatShareSheet(item: $chatShare)
            .sheet(item: $planning) { copy in
                PlanAgainSheet(model: model, template: copy) { planning = nil }
            }
            .alert("Rename hike", isPresented: $renaming) {
                TextField("Name", text: $newTitle)
                Button("Rename") { Task { await model.rename(current, to: newTitle) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// Opens Social's composer with a drawing of the route, ends left off. Nothing posts from here.
    private func post(_ hike: Hike) {
        model.share(hike, image: ShareCard.jpeg(hike, units: model.units, trim: model.shareTrim))
        onClose()
    }
}
