import SwiftUI
import TotalityCore
import TotalityUI

/// Hiking's Ranked section (step 6 mockup, screens 1–5): settings, then the trails with a timed climb.
/// The boards' switches on their own, from a board's gear.
struct RankedSettingsSheet: View {
    let model: HikingModel
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s4) {
                    RankedSection(model: model, settingsOnly: true, onOpenBoard: { _ in })
                    Text("Others see your time, never where you started.")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Ranked", onClose: onClose)
        }
    }
}

struct RankedSection: View {
    let model: HikingModel
    var settingsOnly = false
    let onOpenBoard: (Trail) -> Void
    @State private var state = LoadState.loading
    @State private var reviewing = false
    @State private var editingAudience = false
    @State private var editingTrim = false
    @State private var saving = false

    enum LoadState: Equatable { case loading, ready, failed(HikingModel.RankedError) }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            switch state {
            case .loading:
                StateBanner("Loading ranked settings…", systemImage: "clock")
            case .failed(let error):
                ProblemCard(error == .notSignedIn ? "Sign in to use ranked" : "Couldn't load ranked settings",
                            systemImage: "exclamationmark.triangle",
                            detail: error == .offline ? "You're offline. Reconnect and try again." : "Try again in a moment.") {
                    HeaderPill("Try again") { Task { await load() } }
                }
            case .ready where settingsOnly:
                if let settings = model.ranked { settingsCard(settings) }
            case .ready:
                let season = model.seasonSummary()
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(season.tier.name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                        Text(season.season).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: Space.s2)
                    Text("\(Int(season.points.rounded())) pts")
                        .font(Typeface.statNumber)
                        .foregroundStyle(theme.textPrimary.color)
                }
                .itemCard()
                if let settings = model.ranked { settingsCard(settings) }
            }
            if !settingsOnly { SectionLabel("Timed climbs") }
            let climbs = model.timedClimbs
            if settingsOnly {
                EmptyView()
            } else if climbs.isEmpty {
                EmptyCard("No timed climbs yet", systemImage: "mountain.2")
            } else {
                VStack(spacing: Space.s2) {
                    ForEach(climbs) { trail in climbRow(trail) }
                }
            }
        }
        .task { if model.ranked == nil { await load() } else { state = .ready } }
        .sheet(isPresented: $reviewing) {
            TurnOnRankedSheet(settings: model.ranked ?? RankedSettings(), units: model.units) { turnedOn in
                reviewing = false
                guard let turnedOn else { return }
                Task { await save(turnedOn) }
            }
        }
    }

    private func load() async {
        state = .loading
        if let error = await model.loadRanked() { state = .failed(error) } else { state = .ready }
    }

    private func save(_ settings: RankedSettings) async {
        saving = true
        defer { saving = false }
        if await model.saveRanked(settings) != nil { model.notice = "Ranked settings didn't save. Try again." }
    }

    private func settingsCard(_ settings: RankedSettings) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Toggle(isOn: Binding(get: { settings.enabled }, set: { on in
                if on { reviewing = true } else { var off = settings; off.enabled = false; Task { await save(off) } }
            })) {
                Text("Put me on the boards").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
            }
            .toggleStyle(GlassToggleStyle())
            .disabled(saving)
            setting("Who sees my times", settings.audience.name) { editingAudience = true }
                .sheet(isPresented: $editingAudience) {
                    RankedChoiceSheet(title: "Who sees my times?", options: BoardAudience.allCases,
                                      selection: settings.audience, name: { $0.name }, detail: { $0.detail },
                                      disclosure: "Board results are not encrypted, even when only you can see them.",
                                      action: "Save changes") { audience in
                        editingAudience = false
                        var changed = settings
                        changed.audience = audience
                        Task { await save(changed) }
                    }
                }
            setting("Hide the ends of my route", model.units.trimDistance(settings.trimMetres)) { editingTrim = true }
                .sheet(isPresented: $editingTrim) {
                    TrimSheet(units: model.units, trim: settings.trimMetres) { trim in
                        editingTrim = false
                        var changed = settings
                        changed.trimMetres = trim
                        Task { await save(changed) }
                    }
                }
            Text("Board results are not encrypted, even when only you can see them.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .itemCard()
    }

    private func setting(_ title: String, _ value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                Text(title).font(Typeface.body)
                Spacer(minLength: Space.s2)
                Text(value).font(Typeface.callout)
                Image(systemName: "chevron.right").font(Typeface.caption)
            }
            .foregroundStyle(Theme.current.textPrimary.color)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .disabled(saving)
    }

    private func climbRow(_ trail: Trail) -> some View {
        let theme = Theme.current
        let climb = TimedClimb.of(trail)
        return Button { onOpenBoard(trail) } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "mountain.2").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(trail.name).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    Text([climb.map { model.units.distance($0.metres) }, climb.map { model.units.climb($0.gain) }, trail.difficulty.name]
                        .compactMap { $0 }.joined(separator: " · "))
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
    }
}

private struct RankedChoiceSheet<Option: Identifiable & Equatable>: View {
    let title: String
    var subject: String?
    var context: String?
    let options: [Option]
    @State var selection: Option
    let name: (Option) -> String
    var detail: (Option) -> String? = { _ in nil }
    let disclosure: String
    let action: String
    let onSave: (Option) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(title).font(Typeface.screenTitle).accessibilityAddTraits(.isHeader)
                if let subject {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(subject).font(Typeface.headline)
                        if let context { Text(context).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                    }
                }
                VStack(spacing: Space.s2) {
                    ForEach(options) { option in
                        Button { selection = option } label: {
                            HStack(spacing: Space.s2) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(name(option)).font(Typeface.body)
                                    if let description = detail(option) {
                                        Text(description).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                Spacer(minLength: Space.s2)
                                if selection == option { Image(systemName: "checkmark") }
                            }
                            .frame(minHeight: Metric.headerButton)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(selection == option ? .isSelected : [])
                    }
                }
                .itemCard()
                Text(disclosure).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                HeaderPill(action, isProminent: true, expands: true) { onSave(selection) }
                HeaderPill("Cancel", expands: true) { dismiss() }
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .presentationDragIndicator(.visible)
    }
}

private struct TrimSheet: View {
    let units: HikeUnits
    @State var trim: Int
    let onSave: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        let example = 3.2 * 1609.344
        let remaining = RankedSettings.remaining(hikeMetres: example, trimMetres: Double(trim))
        let end = units.trimDistance(trim, includeUnit: false)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text("Trim each end").font(Typeface.screenTitle).accessibilityAddTraits(.isHeader)
                FilterPills(RankedSettings.trims, selection: $trim) { units.trimDistance($0) }
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Example · \(units.distance(example)) hike")
                    HStack(spacing: Space.s2) {
                        Text(end)
                        Text(units.distance(remaining))
                            .font(Typeface.callout)
                            .frame(maxWidth: .infinity)
                            .padding(Space.s2)
                            .foregroundStyle(theme.accentOn.color)
                            .background(theme.accent.color, in: Capsule())
                        Text(end)
                    }
                }
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .itemCard()
                HeaderPill("Save trim", isProminent: true, expands: true) { onSave(trim) }
                HeaderPill("Cancel", expands: true) { dismiss() }
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .halfSheet()
    }
}

/// Screen 2: what leaves the phone, before ranked turns on.
struct TurnOnRankedSheet: View {
    let settings: RankedSettings
    let units: HikeUnits
    /// The settings to save, or nil for Cancel.
    let onDone: (RankedSettings?) -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("Turn on ranked?")
                        .font(Typeface.screenTitle)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    fact("Board results · Not encrypted", "Totality stores your climb time, its distance and gain, the trail, the season and the day it was sent with your account.")
                    fact("Route · Encrypted on this iPhone", "Boards never get your route. Shared pictures leave off \(units.trimDistance(settings.trimMetres)) at each end.")
                    fact("One day later", "Boards show times without dates. No one sees your hike live.")
                    fact("Who sees my times", "\(settings.audience.name) until you change it")
                    HeaderPill("Turn on ranked", isProminent: true, expands: true) {
                        var on = settings
                        on.enabled = true
                        onDone(on)
                    }
                    HeaderPill("Cancel", expands: true) { onDone(nil) }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
        }
        .presentationDetents([.large])
    }

    private func fact(_ title: String, _ detail: String) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
            Text(detail).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }
}

/// A trail's "Fastest up" board (screens 19–22): this season or all-time, Everyone or Following.
struct TrailBoardView: View {
    static let scopes: [BoardScope] = [.everyone, .following]
    let model: HikingModel
    let trail: Trail
    let onClose: () -> Void
    @State private var allTime = false
    @State private var scope = BoardScope.everyone
    @State private var state = Phase.loading
    @State private var flagging: BoardEntry?
    @State private var showsSettings = false

    enum Phase: Equatable { case loading, ready([BoardEntry]), failed }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    ScreenTitle(trail.name, subtitle: "Fastest up · Board results are not encrypted")
                    FilterPills(["This season", "All-time"], selection: Binding(get: { allTime ? "All-time" : "This season" }, set: { allTime = $0 == "All-time" })) { $0 }
                    FilterPills(Self.scopes, selection: $scope) { $0.label }
                    switch state {
                    case .loading:
                        StateBanner("Loading times…", systemImage: "clock")
                    case .failed:
                        ProblemCard("Couldn't load times", systemImage: "exclamationmark.triangle", detail: "Sign in and check your connection, then try again.") {
                            HeaderPill("Try again") { Task { await load() } }
                        }
                    case .ready(let entries) where entries.isEmpty:
                        EmptyCard(allTime ? "No times yet" : "No times this season", systemImage: "stopwatch") {
                            if !allTime { HeaderPill("View all-time") { allTime = true } }
                        }
                    case .ready(let entries):
                        GlassGroup {
                            VStack(spacing: 0) {
                                ForEach(entries) { entry in
                                    row(entry)
                                    if entry.id != entries.last?.id { Divider() }
                                }
                            }
                        }
                    }
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "info.circle").onTapGesture { model.notice = nil }
                    }
                    Text("\(trail.name) climb · season ends \(Season.ends(model.now()))")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    Text("Times appear one day later. Hike dates are hidden.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let url = TimedClimb.webBoard(trail) {
                        Link("Board on the website", destination: url)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.accent.color)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Ranked", close: "Back", onClose: onClose) {
                HeaderButton("Ranked settings", systemImage: "gearshape") { showsSettings = true }
            }
            .sheet(isPresented: $showsSettings, onDismiss: { Task { await load() } }) {
                RankedSettingsSheet(model: model) { showsSettings = false }
            }
            .task(id: "\(allTime)-\(scope.rawValue)") { await load() }
            .sheet(item: $flagging) { entry in
                RankedChoiceSheet(title: "Review flag",
                                  subject: "\(entry.name) · \(HikeUnits.clock(TimeInterval(entry.seconds)))",
                                  context: "\(trail.name) · Public · Not encrypted",
                                  options: FlagReason.allCases, selection: FlagReason.speed, name: { $0.name },
                                  disclosure: "Reports go to reviewers and are not encrypted.",
                                  action: "Send report for review") { reason in
                    flagging = nil
                    Task { _ = await model.flag(entry, reason: reason) }
                }
            }
        }
    }

    private func load() async {
        state = .loading
        do { state = .ready(try await model.board(for: trail, allTime: allTime, scope: scope)) } catch { state = .failed }
    }

    private func row(_ entry: BoardEntry) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Text("\(entry.rank)").font(Typeface.callout.monospacedDigit()).foregroundStyle(theme.textSecondary.color)
                .frame(minWidth: Space.s5, alignment: .leading)
            Text(entry.mine ? "\(entry.name) · You" : entry.name).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(HikeUnits.clock(TimeInterval(entry.seconds))).font(Typeface.callout.monospacedDigit()).foregroundStyle(theme.textPrimary.color)
            if !entry.mine {
                Menu {
                    Button("Flag this time", systemImage: "flag", role: .destructive) { flagging = entry }
                } label: {
                    Image(systemName: "ellipsis").frame(width: Metric.headerButton, height: Metric.headerButton)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .accessibilityLabel("More for \(entry.name)'s time")
            }
        }
        .padding(Space.s4)
        .contextMenu {
            if !entry.mine { Button("Flag this time", systemImage: "flag", role: .destructive) { flagging = entry } }
        }
    }
}

/// A hike's "Fastest up" line in its details (screen 23).
struct BoardTimeCard: View {
    let time: BoardTime

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text("Fastest up").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: Space.s2)
                if time.seconds > 0 {
                    Text(HikeUnits.clock(time.seconds)).font(Typeface.headline.monospacedDigit()).foregroundStyle(theme.textPrimary.color)
                }
            }
            Text(status).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }

    private var status: String {
        switch time.status {
        case .sent: "On boards. Board results are not encrypted."
        case .waiting: "Waiting to send to boards"
        case .keptOff: "Kept off boards"
        case .notCounted(let reason): "Not counted. " + reason.detail
        }
    }
}
