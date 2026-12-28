import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import TotalityCore
import TotalityUI

/// Hiking opens on Saved with recording controls and the current month's totals above the trail list.
public struct HikingHomeView: View {
    @Bindable private var model: HikingModel
    private let onClose: (() -> Void)?
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var nearbyFilter = NearbyTrailFilter()
    @State private var nearbyTakingLonger = false
    @State private var section = Section.saved
    @State private var monthDate = Date()
    @State private var openTrail: TrailChoice?
    @State private var openHike: Hike?
    @State private var openBoard: Trail?
    @State private var showsRecording = false
    @State private var showsStatistics = false
    @State private var showsTemplates = false
    @State private var showsImporter = false
    @State private var importing: ImportChoice?
    @State private var moving: Trail?
    @State private var pendingRemoval: Trail?
    @State private var groupChoice = GroupChoice.all
    @State private var newGroupName = ""
    @State private var makingGroup = false
    @State private var managing: HikeGroup?
    @State private var renamedGroup = ""
    @State private var renamingGroup = false
    @State private var confirmsDeleteGroup = false

    struct ImportChoice: Identifiable {
        let url: URL
        var id: URL { url }
    }

    enum GroupChoice: Hashable {
        case all, group(UUID)
    }

    enum Section: String, CaseIterable, Hashable {
        case nearby = "Nearby", saved = "Saved", hikes = "Hikes", ranked = "Ranked"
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
        VStack(spacing: 0) {
            header
            content
        }
        .background(Backdrop())
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.findTrails, ready: model.phase == .ready) { section = .nearby }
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
        }
        .onChange(of: section) {
            if section == .nearby, model.nearbyState == .idle {
                Task { await model.loadNearby() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            monthDate = Date()
        }
        .onChange(of: timeZone) { monthDate = Date() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { monthDate = Date() }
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
        .confirmationDialog(
            pendingRemoval.map { "Remove “\($0.name)” from saved trails?" } ?? "Remove this saved trail?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { trail in
            Button("Remove from saved", role: .destructive) { Task { await model.forget(trail) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $moving) { trail in
            MoveToGroupView(model: model, trail: trail) { moving = nil }
        }
        .sheet(isPresented: $showsTemplates) {
            TemplatesView(model: model) { showsTemplates = false }
        }
        .sheet(isPresented: $showsStatistics) {
            StatisticsView(model: model) { showsStatistics = false } onOpenHike: { hike in
                showsStatistics = false
                section = .hikes
                openHike = hike
            }
        }
        .alert("New group", isPresented: $makingGroup) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                Task {
                    if let group = await model.createGroup(named: newGroupName) { groupChoice = .group(group.id) }
                    newGroupName = ""
                }
            }
            Button("Cancel", role: .cancel) { newGroupName = "" }
        } message: {
            Text("Up to \(HikeGroup.maxNameLength) characters. Sealed with your key like the trails.")
        }
        .alert("Rename group", isPresented: $renamingGroup) {
            TextField("Name", text: $renamedGroup)
            Button("Rename") {
                if let managing { Task { await model.renameGroup(managing, to: renamedGroup) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this group?", isPresented: $confirmsDeleteGroup, titleVisibility: .visible) {
            Button("Delete group", role: .destructive) {
                if let managing {
                    groupChoice = .all
                    Task { await model.deleteGroup(managing) }
                }
            }
        } message: {
            Text("Its trails move to All saved. None are deleted.")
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
            RecordingView(model: model) { showsRecording = false }
        }
        #else
        .sheet(isPresented: $showsRecording) {
            RecordingView(model: model) { showsRecording = false }
        }
        #endif
    }

    /// A .gpx handed over from Files or a share sheet opens the import screen on Saved.
    private func takePendingImport() {
        guard !model.importsClosed, model.phase == .ready, let url = model.pendingImport else { return }
        model.pendingImport = nil
        section = .saved
        importing = ImportChoice(url: url)
    }

    private func openRequested() {
        if let hike = model.takeRequestedHike() {
            section = .hikes
            openHike = hike
            return
        }
        guard model.phase == .ready, let item = model.requestedItem else { return }
        model.requestedItem = nil
        if item.hasPrefix(TripTemplate.itemPrefix) {
            model.requestedTemplate = UUID(uuidString: String(item.dropFirst(TripTemplate.itemPrefix.count)))
            showsTemplates = true
        } else if let id = UUID(uuidString: item), let hike = model.hikes.first(where: { $0.id == id }) {
            section = .hikes
            openHike = hike
        } else if model.trail(item) != nil {
            section = .saved
            openTrail = TrailChoice(id: item)
        }
    }

    private var header: some View {
        ModuleHeader("Hiking", onBack: onClose) {
            AskTotalityButton(context: AIAskContext(module: .hiking))
            if model.phase == .ready {
                HeaderButton("Templates", systemImage: "square.on.square") { showsTemplates = true }
                HeaderButton("Statistics", systemImage: "chart.bar.fill") { showsStatistics = true }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    private func recoveryCard(_ draft: RecordingDraft) -> some View {
        let theme = Theme.current
        return GlassGroup {
            VStack(alignment: .leading, spacing: Space.s3) {
                Label("Carry on with your hike?", systemImage: "figure.hiking")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text("\(draft.title) · \(model.units.distance(draft.metres)) · \(HikeUnits.shortDuration(draft.movingSeconds)) saved")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        HeaderPill("Carry on", systemImage: "play.fill", isProminent: true) {
                            model.resumeRecoveredRecording()
                        }
                        HeaderPill("Save") {
                            Task {
                                if let hike = await model.finishRecoveredRecording() {
                                    section = .hikes
                                    openHike = hike
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Discard", role: .destructive) {
                            model.discardRecoveredRecording()
                        }
                        .font(Typeface.callout)
                        .foregroundStyle(theme.danger.color)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HeaderPill("Carry on", systemImage: "play.fill", isProminent: true, expands: true) {
                            model.resumeRecoveredRecording()
                        }
                        HeaderPill("Save", expands: true) {
                            Task {
                                if let hike = await model.finishRecoveredRecording() {
                                    section = .hikes
                                    openHike = hike
                                }
                            }
                        }
                        Button("Discard", role: .destructive) {
                            model.discardRecoveredRecording()
                        }
                        .font(Typeface.callout)
                        .foregroundStyle(theme.danger.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, Space.s1)
                    }
                }
            }
        }
    }

    private var recordCard: some View {
        GlassGroup {
            SideBySide(alignment: .center) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("RECORD")
                        .font(Typeface.tileLabel)
                        .tracking(Typeface.tileLabelTracking)
                    Text(recordStatus)
                        .font(Typeface.caption)
                }
                .foregroundStyle(Theme.current.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.recording != nil {
                    HeaderPill("View recording", systemImage: "record.circle", isProminent: true) { showsRecording = true }
                } else if model.recoverableRecording != nil {
                    HeaderPill("Carry on", systemImage: "play.fill", isProminent: true) { model.resumeRecoveredRecording() }
                } else {
                    StartHikePill(model: model, title: "Start", systemImage: "figure.hiking") { model.startRecording() }
                        .accessibilityLabel(model.locationAccess == .denied ? "Open Settings to allow location" : "Start recording a hike")
                }
            }
        }
    }

    private var recordStatus: String {
        if model.recording != nil { return "Hike in progress" }
        if model.recoverableRecording != nil { return "Unfinished hike waiting above" }
        switch model.locationAccess {
        case .allowed: return "GPS ready"
        case .notAsked: return "Uses your location"
        case .denied: return "Location is off"
        }
    }

    private var monthlyStats: some View {
        var calendar = self.calendar
        calendar.timeZone = timeZone
        let totals = HikeStatistics.monthlyTotals(for: model.hikes, at: monthDate, calendar: calendar)
        let units = model.units
        let month = monthDate.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).month(.wide))
        let detail = switch totals.hikes {
        case 0: "No hikes yet"
        case 1: "1 hike"
        default: "\(totals.hikes) hikes"
        }
        return SideBySide {
            StatTile(month, value: units.monthlyDistance(totals.metres, locale: locale), detail: detail)
            StatTile("Climbed", value: units.height(totals.climb), detail: "this month")
        }
    }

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
                if let draft = model.recoverableRecording, model.recording == nil {
                    recoveryCard(draft)
                        .padding(.top, Space.s4)
                    recordCard
                } else {
                    recordCard
                        .padding(.top, Space.s4)
                }
                monthlyStats
                if model.unreadableHikes > 0 {
                    Text("Totals only include hikes that could be opened.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                FilterPills(Section.allCases, selection: $section) { $0.rawValue }
                ScreenTitle(title, subtitle: subtitle)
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
                case .nearby:
                    nearby.task(id: model.nearbyState) {
                        nearbyTakingLonger = false
                        guard model.nearbyState == .loading else { return }
                        do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        if model.nearbyState == .loading, !Task.isCancelled { nearbyTakingLonger = true }
                    }
                case .saved: savedList
                case .hikes: hikeList
                case .ranked: RankedSection(model: model) { openBoard = $0 }
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s5)
        }
    }

    private var title: String {
        switch section {
        case .nearby: "Trails near you"
        case .saved: "Saved trails"
        case .hikes: "Your hikes"
        case .ranked: "Ranked"
        }
    }

    private var subtitle: String? {
        switch section {
        // With location off there's nothing to search around or refresh, so the line would mislead.
        case .nearby: model.nearbyState == .noLocation
            ? nil : "Within \(model.units.trimDistance(OverpassTrails.radius))"
        case .saved: model.saved.isEmpty ? nil : "Kept on this iPhone for offline use"
        case .hikes: model.hikes.isEmpty ? nil : "Encrypted on this iPhone"
        case .ranked: nil
        }
    }

    // MARK: Nearby

    @ViewBuilder
    private var nearby: some View {
        let theme = Theme.current
        switch model.nearbyState {
        case .idle where model.nearby.isEmpty, .loading where model.nearby.isEmpty:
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
                    if !model.saved.isEmpty {
                        SectionLabel("Saved offline")
                        ForEach(model.saved) { trail in trailRow(trail) }
                    }
                }
                ForEach(matches) { match in
                    trailRow(match.trail, timed: match.timed)
                }
                if matches.contains(where: { $0.timed }) {
                    Text(OpenMeteoElevation.credit).font(Typeface.micro).foregroundStyle(theme.textSecondary.color)
                }
            }
            credit
        }
    }

    private var nearbyFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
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

    private func trailRow(_ trail: Trail, timed: Bool = false) -> some View {
        let theme = Theme.current
        let units = model.units
        return VStack(alignment: .leading, spacing: Space.s3) {
            Button {
                openTrail = TrailChoice(id: trail.id)
            } label: {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if timed, let profile = trail.profile {
                        ElevationProfile(heights: profile, units: units)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text(trail.name)
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: Space.s2)
                        DifficultyBadge(difficulty: trail.difficulty)
                    }
                    HStack(spacing: Space.s3) {
                        Text(units.distance(trail.metres)).foregroundStyle(theme.textPrimary.color)
                        if let climb = trail.climb { Text(units.climb(climb)) }
                        if model.nearbyState == .ready, let here = model.here { Text("\(units.distance(trail.distance(from: here))) away") }
                        if let group = model.group(named: trail.groupID) { Text(group.name) }
                        if model.isSaved(trail) { Label("Saved", systemImage: "arrow.down.circle.fill").labelStyle(.titleAndIcon) }
                    }
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint("Shows the trail")
            if timed {
                Button { openBoard = trail } label: {
                    HStack(spacing: Space.s2) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("Timed climb").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                            Text("Public · Not encrypted").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: Space.s2)
                        Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .itemCard()
        .buttonStyle(SoftPress())
    }

    private var credit: some View {
        Text(OverpassTrails.credit)
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    // MARK: Saved

    @ViewBuilder
    private var savedList: some View {
        let theme = Theme.current
        let selected: UUID? = { if case .group(let id) = groupChoice { id } else { nil } }()
        // A group deleted elsewhere falls back to All saved.
        let shown = model.savedTrails(in: selected.flatMap { model.group(named: $0) == nil ? nil : $0 })
        if !model.groups.isEmpty || !model.saved.isEmpty {
            groupChips
        }
        if model.saved.isEmpty {
            HikingMessage(systemImage: "arrow.down.circle", title: "No saved trails")
        } else if shown.isEmpty, let group = model.group(named: selected) {
            HikingMessage(systemImage: "folder", title: "Nothing in \(group.name) yet")
        } else {
            ForEach(shown) { trail in
                trailRow(trail)
                    .contextMenu {
                        Button("Move to group", systemImage: "folder") { moving = trail }
                        Divider()
                        Button("Remove from saved", systemImage: "trash", role: .destructive) { pendingRemoval = trail }
                    }
            }
            credit
        }
        Button {
            showsImporter = true
        } label: {
            Label("Import a GPX file", systemImage: "square.and.arrow.down")
                .font(Typeface.callout)
                .foregroundStyle(theme.accent.color)
                .frame(maxWidth: .infinity)
                .padding(Space.s3)
                .neumorphic(.raised, in: Capsule())
        }
        .buttonStyle(SoftPress())
    }

    /// "All saved" and each group, then New group and the group menu.
    private var groupChips: some View {
        let theme = Theme.current
        let selected: GroupChoice = {
            if case .group(let id) = groupChoice, model.group(named: id) != nil { return .group(id) }
            return .all
        }()
        let choices = [GroupChoice.all] + model.groups.map { GroupChoice.group($0.id) }
        return VStack(alignment: .leading, spacing: Space.s2) {
            FilterPills(choices, selection: $groupChoice) { choice in
                switch choice {
                case .all: "All saved · \(model.saved.count)"
                case .group(let id): "\(model.group(named: id)?.name ?? "Group") · \(model.savedTrails(in: id).count)"
                }
            }
            HStack(spacing: Space.s4) {
                Button { makingGroup = true } label: { Label("New group", systemImage: "plus") }
                if case .group(let id) = selected, let group = model.group(named: id) {
                    Menu {
                        Button("Rename \u{201C}\(group.name)\u{201D}", systemImage: "pencil") {
                            managing = group
                            renamedGroup = group.name
                            renamingGroup = true
                        }
                        Button("Delete group", systemImage: "trash", role: .destructive) {
                            managing = group
                            confirmsDeleteGroup = true
                        }
                    } label: {
                        Label("Manage group", systemImage: "ellipsis.circle")
                    }
                }
            }
            .font(Typeface.callout)
            .foregroundStyle(theme.accent.color)
        }
    }

    // MARK: Hikes

    @ViewBuilder
    private var hikeList: some View {
        let theme = Theme.current
        if model.hikes.isEmpty {
            EmptyCard(
                "No hikes yet", systemImage: "figure.hiking",
                detail: "Your recorded hikes are end-to-end encrypted and sync across your devices."
            ) {
                if model.recording != nil {
                    HeaderPill("View recording", isProminent: true) { showsRecording = true }
                } else if model.recoverableRecording != nil {
                    HeaderPill("Carry on", systemImage: "play.fill", isProminent: true) { model.resumeRecoveredRecording() }
                } else {
                    StartHikePill(model: model, title: "Start recording") { model.startRecording() }
                }
            }
        } else {
            ForEach(model.hikes) { hike in
                Button {
                    openHike = hike
                } label: {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(hike.title)
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                        HStack(spacing: Space.s3) {
                            Text(model.units.distance(hike.metres)).foregroundStyle(theme.textPrimary.color)
                            Text(model.units.climb(hike.climb))
                            Text(HikeUnits.shortDuration(hike.seconds))
                            Spacer(minLength: 0)
                            Text(hike.startedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                        .font(Typeface.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                    }
                    .itemCard()
                }
                .buttonStyle(SoftPress())
            }
        }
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
