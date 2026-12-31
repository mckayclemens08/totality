import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import TotalityCore
import TotalityUI

/// Hiking opens on the last area's trails and what's kept, with Record a hike above them.
public struct HikingHomeView: View {
    @Bindable private var model: HikingModel
    private let onClose: (() -> Void)?
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @State private var nearbyFilter = NearbyTrailFilter()
    @State private var nearbyTakingLonger = false
    @State private var section = Section.nearby
    @State private var showsSaved = false
    @State private var showsHikes = false
    @State private var openTrail: TrailChoice?
    @State private var openHike: Hike?
    @State private var openBoard: Trail?
    @State private var showsRecording = false
    @State private var showsStatistics = false
    @State private var showsTemplates = false
    #if DEBUG
    @State private var debugPlan: TripTemplate?
    #endif
    @State private var showsImporter = false
    @State private var showsUnits = false
    @State private var importing: ImportChoice?
    @State private var confirmsDiscardRecovered = false
    @State private var confirmsFinishRecovered = false

    struct ImportChoice: Identifiable {
        let url: URL
        var id: URL { url }
    }

    enum Section: String, CaseIterable, Hashable {
        case nearby = "Near you", saved = "Saved", hikes = "Your hikes", ranked = "Ranked"
    }

    struct TrailChoice: Identifiable {
        let id: String
    }

    public init(model: HikingModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    /// The page and what it watches, apart from its sheets: in one piece the compiler gives up on it.
    private var page: some View {
        Group {
            if showsSaved {
                SavedTrailsView(model: model, onBack: { showsSaved = false }, onOpen: { openTrail = TrailChoice(id: $0.id) },
                                onImport: { showsImporter = true })
            } else {
                VStack(spacing: 0) {
                    header
                    content
                }
                .background(Backdrop())
                .edgeSwipeBack(onClose)
            }
        }
        .onHomeShortcut(.findTrails, ready: model.phase == .ready) {
            showsSaved = false
            section = .nearby
            if model.nearbyState == .idle { Task { await model.loadNearby() } }
        }
        .onHomeShortcut(.recordHike, ready: model.phase == .ready) {
            if model.recording != nil {
                showsRecording = true
            } else if model.recoverableRecording == nil, model.locationAccess != .denied {
                model.startRecording()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { undoBar }
        .task {
            if model.phase == .loading { await model.load() }
            openRequested()
            takePendingImport()
            #if DEBUG
            openDebugPage()
            #endif
        }
        .onChange(of: section) {
            if section == .nearby, model.nearbyState == .idle {
                Task { await model.loadNearby() }
            }
        }
        .onChange(of: model.locationAccess) { _, access in
            guard access == .allowed, model.nearbyState == .noLocation else { return }
            Task { await model.loadNearby() }
        }
        .onChange(of: model.requestedItem) { openRequested() }
        .onChange(of: model.requestedHike, initial: true) { openRequested() }
        .onChange(of: model.phase) { openRequested() }
        .onChange(of: model.pendingImport) { takePendingImport() }
        .onChange(of: model.importsClosed) { _, closed in
            if closed {
                importing = nil
                showsImporter = false
            }
        }
    }

    public var body: some View {
        page
        .picksFiles(isPresented: $showsImporter, types: [.gpx, .xml]) { urls in
            if !model.importsClosed, let url = urls.first { importing = ImportChoice(url: url) }
        }
        .sheet(item: $importing) { choice in
            GPXImportView(model: model, url: choice.url) { importing = nil }
        }
        #if DEBUG
        .sheet(item: $debugPlan) { plan in PlanAgainSheet(model: model, template: plan) { debugPlan = nil } }
        #endif
        .sheet(isPresented: $showsTemplates) {
            TemplatesView(model: model) { showsTemplates = false }
        }
        .sheet(isPresented: $showsStatistics) {
            StatisticsView(model: model) { showsStatistics = false } onOpenHike: { hike in
                showsStatistics = false
                openHike = hike
            }
        }
        .sheet(isPresented: $showsHikes) {
            HikesView(model: model) { showsHikes = false } onRecord: {
                showsHikes = false
                if model.recording != nil { showsRecording = true } else { model.startRecording() }
            }
        }
        .sheet(isPresented: $showsUnits) {
            AppUnitsSheet(defaults: model.rankedDefaults ?? .standard) { showsUnits = false }
        }
        .confirmationDialog("Discard the unfinished hike?", isPresented: $confirmsDiscardRecovered, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { model.discardRecoveredRecording() }
        } message: {
            Text("The route recorded so far will be lost.")
        }
        .confirmationDialog("Finish the hike there?", isPresented: $confirmsFinishRecovered, titleVisibility: .visible) {
            Button("Finish it there") {
                Task {
                    if let hike = await model.finishRecoveredRecording() {
                        openHike = hike
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.recording != nil) { _, isOn in if isOn { showsRecording = true } }
        .sheet(item: $openTrail) { choice in
            TrailDetailView(model: model, trailID: choice.id) { openTrail = nil } onStart: {
                openTrail = nil
            }
        }
        .sheet(item: $openBoard) { trail in
            TrailBoardView(model: model, trail: trail) { openBoard = nil }
        }
        .sheet(item: $openHike) { hike in
            HikeDetailView(model: model, hike: hike) { openHike = nil }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showsRecording) {
            RecordingView(model: model) { showsRecording = false } onFinished: { openHike = $0 }
        }
        #else
        .sheet(isPresented: $showsRecording) {
            RecordingView(model: model) { showsRecording = false } onFinished: { openHike = $0 }
        }
        #endif
    }

    /// A .gpx handed over from Files or a share sheet opens the import screen on Saved.
    private func takePendingImport() {
        guard !model.importsClosed, model.phase == .ready, let url = model.pendingImport else { return }
        model.pendingImport = nil
        showsSaved = true
        importing = ImportChoice(url: url)
    }

    private func openRequested() {
        if let hike = model.takeRequestedHike() {
            openHike = hike
            return
        }
        guard model.phase == .ready, let item = model.requestedItem else { return }
        model.requestedItem = nil
        if item.hasPrefix(TripTemplate.itemPrefix) {
            model.requestedTemplate = UUID(uuidString: String(item.dropFirst(TripTemplate.itemPrefix.count)))
            showsTemplates = true
        } else if let id = UUID(uuidString: item), let hike = model.hikes.first(where: { $0.id == id }) {
            openHike = hike
        } else if model.trail(item) != nil {
            openTrail = TrailChoice(id: item)
        }
    }

    /// The front-page header. Home is in the bar at the foot, and swiping from the left edge still goes back.
    private var header: some View {
        HStack(spacing: Space.s2) {
            ScreenTitle("Hiking").lineLimit(1).minimumScaleFactor(0.7)
            if model.phase == .ready {
                HeaderMenu("Add", systemImage: "plus") {
                    Button("Bring in a GPX file", systemImage: "square.and.arrow.down") { showsImporter = true }
                    Button("Plan a trip", systemImage: "calendar") { showsTemplates = true }
                }
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Statistics", systemImage: "chart.bar.fill") { showsStatistics = true }
                    Button("Units", systemImage: "gearshape") { showsUnits = true }
                    AskTotalityMenuButton(context: AIAskContext(module: .hiking))
                    if model.recoverableRecording != nil {
                        Button("Discard unfinished hike", systemImage: "trash", role: .destructive) { confirmsDiscardRecovered = true }
                    }
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    /// The picture with Record on it. An unfinished hike takes its place, so Carry on shows once.
    @ViewBuilder
    private var hero: some View {
        if model.recording == nil, let draft = model.recoverableRecording {
            recoveryCard(draft)
        } else {
            ZStack(alignment: .bottom) {
                TrailArt(height: Space.s8 * 3)
                Group {
                    if model.recording != nil {
                        HeaderPill("View recording", systemImage: "record.circle", isProminent: true, expands: true, isOnPicture: true) { showsRecording = true }
                    } else {
                        StartHikePill(model: model, title: "Record a hike", expands: true, isOnPicture: true) { model.startRecording() }
                    }
                }
                .padding(Space.s4)
            }
        }
    }

    private func recoveryCard(_ draft: RecordingDraft) -> some View {
        let theme = Theme.current
        let saved = draft.updatedAt.formatted(date: Calendar.current.isDateInToday(draft.updatedAt) ? .omitted : .abbreviated, time: .shortened)
        return GlassGroup {
            VStack(spacing: Space.s3) {
                TileIconSquare("figure.hiking", color: theme.success.color, size: Metric.headerButton)
                Text("Carry on with your hike?")
                    .font(Typeface.screenTitle)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)
                Text("\(draft.title), \(model.units.distance(draft.metres)), saved at \(saved).")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                HeaderPill("Carry on", isProminent: true) { model.resumeRecoveredRecording() }
                HeaderPill("Finish it there", primaryText: true) { confirmsFinishRecovered = true }
            }
            .frame(maxWidth: .infinity)
        }
    }

    #if DEBUG
    private func openDebugPage() {
        switch model.debugPage {
        case "trail": openTrail = model.saved.first.map { TrailChoice(id: $0.id) }
        case "recording": showsRecording = true
        case "hike-done": openHike = model.hikes.first
        case "hsaved": showsSaved = true
        case "hikes": showsHikes = true
        case "hstats": showsStatistics = true
        case "plan":
            debugPlan = model.saved.first.map {
                TripTemplate(trailID: $0.id, trailName: $0.name, trailMetres: $0.metres,
                             packing: ["Water", "Snacks", "Layers", "Map", "Headlamp", "Sunscreen", "Hat", "Poles", "First aid"])
            }
        case "ranked", "rankset": openBoard = model.saved.first
        default: break
        }
    }
    #endif

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ScrollView { loadingCards.padding(Space.s4) }
        case .failed:
            HikingMessage(
                systemImage: "lock.slash", title: "Hiking can't open",
                detail: "Your hikes couldn't be read on this iPhone. Your other content isn't affected."
            )
            .frame(maxHeight: .infinity)
        case .ready:
            if section == .nearby {
                sectionScroll.refreshable { await model.pull() }
            } else {
                sectionScroll
            }
        }
    }

    private var sectionScroll: some View {
        let theme = Theme.current
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                hero
                    .padding(.top, Space.s4)
                FilterPills(Section.allCases, selection: Binding(get: { section }, set: { chosen in
                    if chosen == .saved { showsSaved = true; return }
                    if chosen == .hikes { showsHikes = true; return }
                    section = chosen
                    if chosen == .nearby, model.nearbyState == .idle, model.nearby.isEmpty { Task { await model.loadNearby() } }
                })) { $0.rawValue }
                if let notice = model.notice {
                    Text(notice)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(4))
                            if model.notice == notice { model.notice = nil }
                        }
                }
                switch section {
                // An unfinished hike is asked about on its own; the trails come back once it's settled.
                case .nearby where model.recording == nil && model.recoverableRecording != nil:
                    EmptyView()
                case .nearby:
                    nearby.task(id: model.nearbyState) {
                        nearbyTakingLonger = false
                        guard model.nearbyState == .loading else { return }
                        do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        if model.nearbyState == .loading, !Task.isCancelled { nearbyTakingLonger = true }
                    }
                case .saved: EmptyView()
                case .hikes: EmptyView()
                case .ranked: RankedSection(model: model) { openBoard = $0 }
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s5)
        }
    }

    // MARK: Nearby

    @ViewBuilder
    private var nearby: some View {
        let theme = Theme.current
        switch model.nearbyState {
        case .idle where model.nearby.isEmpty:
            EmptyCard("Trails near you", systemImage: "map") {
                StartHikePill(model: model, title: "Find trails") { Task { await model.loadNearby() } }
            }
        case .loading where model.nearby.isEmpty:
            if nearbyTakingLonger {
                HikingMessage(systemImage: "map", title: "Nearby is taking longer")
            } else {
                loadingCards
            }
        case .noLocation where model.nearby.isEmpty:
            EmptyCard("Location is off for Totality", systemImage: "location.slash", detail: "Trails nearby and recording need it.") {
                StartHikePill(model: model, title: "Try again", systemImage: "arrow.clockwise") { Task { await model.pull() } }
            }
        case .locationUnavailable where model.nearby.isEmpty:
            EmptyCard("Couldn’t find your location", systemImage: "location.slash", detail: "Try again with a clearer view of the sky.") {
                HeaderPill("Try again", systemImage: "arrow.clockwise") { Task { await model.pull() } }
            }
        case .offline where model.nearby.isEmpty:
            ProblemCard("You're offline", systemImage: "wifi.slash", detail: "A connection is needed to find nearby trails. You can still open saved trails and hikes or record without a signal.")
        case .failed where model.nearby.isEmpty:
            EmptyCard("Trails couldn’t load", systemImage: "exclamationmark.arrow.triangle.2.circlepath", detail: "The trail service is busy or didn’t answer.") {
                HeaderPill("Try again", systemImage: "arrow.clockwise") { Task { await model.pull() } }
            }
        default:
            if model.nearbyState == .noLocation {
                Label("Location is off. Showing the last trail list.", systemImage: "location.slash")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if model.nearbyState == .locationUnavailable {
                Label("Couldn't find your location. This is the last list.", systemImage: "location.slash")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if model.nearbyState == .offline || model.nearbyState == .failed {
                let offline = model.nearbyState == .offline
                StateBanner(offline ? "You're offline" : "Couldn't refresh nearby trails",
                            systemImage: offline ? "wifi.slash" : "exclamationmark.triangle",
                            detail: "Showing the last trail list.")
            }
            if model.nearbyState == .locationUnavailable || model.nearbyState == .failed {
                HeaderPill("Try again", systemImage: "arrow.clockwise") { Task { await model.pull() } }
            }
            if model.nearby.isEmpty {
                HikingMessage(systemImage: "map", title: "No named trails nearby", detail: "OpenStreetMap has no named hiking trails within this distance.")
            } else {
                nearbyFilters
                let matches = nearbyFilter.matches(model.nearby, saved: model.saved)
                if matches.isEmpty {
                    EmptyCard("No matching trails", systemImage: "mountain.2") {
                        HeaderPill("Clear filters") { nearbyFilter = NearbyTrailFilter() }
                    }
                } else {
                    GlassGroup {
                        LazyVStack(spacing: 0) {
                            ForEach(matches) { match in
                                if match.id != matches.first?.id { Divider() }
                                let away = model.nearbyState == .ready ? model.here.map { model.units.distance(match.trail.distance(from: $0)) + " away" } : nil
                                TrailRow(model: model, trail: match.trail, trailing: model.isSaved(match.trail) ? "Saved" : away) {
                                    openTrail = TrailChoice(id: match.trail.id)
                                }
                                if match.timed {
                                    Button { openBoard = match.trail } label: {
                                        Label("Timed climb · Public · Not encrypted", systemImage: "flag")
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(SoftPress())
                                }
                            }
                        }
                    }
                    if matches.contains(where: { $0.timed }) {
                        Text(OpenMeteoElevation.credit).font(Typeface.micro).foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            credit
        }
    }

    private var nearbyFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                let short = model.units.metric ? "Under 8 km" : "Under 5 miles"
                FilterPill(nearbyFilter.shortOnly ? short + " ×" : short, isSelected: nearbyFilter.shortOnly) {
                    nearbyFilter.shortOnly.toggle()
                }
                FilterPill(nearbyFilter.offlineOnly ? "Offline ×" : "Offline", isSelected: nearbyFilter.offlineOnly) {
                    nearbyFilter.offlineOnly.toggle()
                }
                FilterPill(nearbyFilter.timedOnly ? "Timed climb ×" : "Timed climb", isSelected: nearbyFilter.timedOnly) {
                    nearbyFilter.timedOnly.toggle()
                }
                ForEach(Difficulty.allCases, id: \.self) { difficulty in
                    let selected = nearbyFilter.difficulty == difficulty
                    FilterPill(selected ? difficulty.name + " ×" : difficulty.name, isSelected: selected) {
                        nearbyFilter.difficulty = selected ? nil : difficulty
                    }
                }
            }
        }
        .scrollClipDisabled()
    }

    private var credit: some View {
        let saved = model.nearbyFetchedAt.map { " Saved \($0.formatted(.dateTime.month(.abbreviated).day()))." } ?? ""
        return Text("\(OverpassTrails.credit).\(saved)")
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private var loadingCards: some View {
        LoadingCard("Hiking", status: "Finding nearby trails")
    }

    @ViewBuilder
    private var undoBar: some View {
        if let deleted = model.recentlyDeleted {
            UndoBar("Deleted “\(deleted.title)”", until: model.undoUntil) { model.undoDelete() }
                .padding(Space.s4)
        }
    }
}
