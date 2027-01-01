import SwiftUI
import TotalityCore
import TotalityUI

/// Every recorded hike, newest first, with Statistics and the month's totals under them.
struct HikesView: View {
    let model: HikingModel
    let onClose: () -> Void
    let onRecord: () -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @State private var openHike: Hike?
    @State private var showsStatistics = false
    @State private var renaming: Hike?
    @State private var newTitle = ""
    @State private var exporting: Hike?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if model.unreadableHikes > 0 {
                        Text("Totals only include hikes that could be opened.")
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.textSecondary.color)
                    }
                    if model.hikes.isEmpty {
                        EmptyCard(
                            "No hikes yet", systemImage: "figure.hiking",
                            detail: "Your recorded hikes are end-to-end encrypted and sync across your devices."
                        ) {
                            if model.recording != nil {
                                HeaderPill("View recording", isProminent: true, action: onRecord)
                            } else if model.recoverableRecording == nil {
                                StartHikePill(model: model, title: "Start recording", action: onRecord)
                            }
                        }
                    } else {
                        list
                        HeaderPill("Statistics", expands: true, primaryText: true) { showsStatistics = true }
                        monthly
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Your hikes", close: "Back", onClose: onClose)
            .overlay(alignment: .bottom) {
                if let deleted = model.recentlyDeleted {
                    UndoBar("Deleted “\(deleted.title)”", until: model.undoUntil) { model.undoDelete() }
                        .padding(Space.s4)
                }
            }
            .sheet(item: $openHike) { hike in
                HikeDetailView(model: model, hike: hike) { openHike = nil }
            }
            .sheet(isPresented: $showsStatistics) {
                StatisticsView(model: model) { showsStatistics = false } onOpenHike: { hike in
                    showsStatistics = false
                    openHike = hike
                }
            }
            .sheet(item: $exporting) { hike in
                GPXExportView(model: model, hike: hike) { exporting = nil }
            }
            .alert("Rename hike", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newTitle)
                Button("Rename") {
                    if let hike = renaming { Task { await model.rename(hike, to: newTitle) } }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var list: some View {
        GlassGroup {
            LazyVStack(spacing: 0) {
                ForEach(model.hikes) { hike in
                    row(hike)
                    if hike.id != model.hikes.last?.id { Divider() }
                }
            }
        }
    }

    private func row(_ hike: Hike) -> some View {
        let theme = Theme.current
        return Button { openHike = hike } label: {
            HStack(spacing: Space.s3) {
                TrailArt(height: Metric.headerButton)
                    .frame(width: Metric.headerButton)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(hike.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    Text(hike.startedAt.formatted(.dateTime.month(.abbreviated).day()))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: Space.s2)
                Text(model.units.distance(hike.metres))
                    .font(Typeface.callout)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s4)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                newTitle = hike.title
                renaming = hike
            }
            Button("Send GPX", systemImage: "square.and.arrow.up") { exporting = hike }
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(hike) }
        }
    }

    private var monthly: some View {
        var calendar = self.calendar
        calendar.timeZone = timeZone
        let now = model.now()
        let totals = HikeStatistics.monthlyTotals(for: model.hikes, at: now, calendar: calendar)
        let units = model.units
        let month = now.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).month(.wide))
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
}
