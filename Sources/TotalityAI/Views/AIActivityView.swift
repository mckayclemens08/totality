import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// The sealed record of reads, proposal outcomes, and grant changes.
public struct AIActivityView: View {
    public enum Filter: String, CaseIterable, Hashable, Sendable {
        case all = "All"
        case sent = "Sent"
        case changes = "Changed"
        case reads = "Read"

        func includes(_ entry: AIActivityEntry) -> Bool {
            switch self {
            case .reads: entry.kind == .read
            case .sent: entry.sent == true || (entry.kind == .proposed && entry.outcome == .ok
                && ["Send", "Reply", "Post", "Share"].contains { entry.what.hasPrefix($0) })
            case .changes: entry.kind != .read && !Filter.sent.includes(entry)
            case .all: true
            }
        }
    }

    @Bindable private var model: AIModel
    private let onOpenSource: ((SearchHit) -> Void)?
    private let onDone: () -> Void
    @State private var filter = Filter.all
    @State private var confirmingClear = false
    @State private var exporting = false
    @State private var export: ActivityExport?
    @State private var exportFailed = false
    @State private var preparingExport = false
    @State private var page: AIActivityPage?
    @State private var pageStarts: [AIActivityPage.Cursor] = []
    @State private var hasActivity = false
    @State private var pageFailed = false

    #if DEBUG
    /// Made-up entries for pictures, held in memory. Nil entries with no failure is still loading.
    @MainActor private static var debugLog: (entries: [AIActivityEntry]?, failed: Bool)?

    @MainActor public static func useDebugSample(state: String, now: Date = Date()) {
        let entries = [("Sent “I’ll bring the stove” to Dana", "You approved", 600.0, true),
                       ("Read Calendar for today", nil, 660.0, false),
                       ("Shared busy times with Trail Crew", nil, 90_000.0, true)].map { line, result, ago, sent in
            AIActivityEntry(date: now.addingTimeInterval(-ago), moduleName: "Sample",
                            kind: sent ? .proposed : .read, what: line, result: result, outcome: .ok, sent: sent)
        }
        switch state {
        case "loading": debugLog = (nil, false)
        case "failed": debugLog = (nil, true)
        case "empty": debugLog = ([], false)
        default: debugLog = (entries, false)
        }
    }
    #endif

    private struct PageRequest: Hashable {
        let filter: Filter
        let revision: Int
    }

    public init(model: AIModel, onOpenSource: ((SearchHit) -> Void)? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.onOpenSource = onOpenSource
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Metric.tileGap) {
            ModuleHeader("What it did", backTitle: "Back to Ask Totality", onBack: onDone) {
                if hasActivity {
                    HeaderButton("Export activity", systemImage: "square.and.arrow.up") { preparingExport = true }
                        .disabled(preparingExport || exporting)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metric.tileGap) {
                    FilterPills(Filter.allCases, selection: $filter) { $0.rawValue }
                        .accessibilityLabel("Activity filters")

                    if pageFailed {
                        Text("Couldn’t open activity.")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                            .itemCard()
                    } else if let page, page.entries.isEmpty {
                        Text("No activity to show.")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                            .itemCard()
                    } else if let page {
                        LazyVStack(spacing: 0) {
                            ForEach(page.entries) { entry in
                                if entry.id != page.entries.first?.id { Divider() }
                                activityRow(entry, theme: theme)
                            }
                        }
                        .itemCard()
                        if !pageStarts.isEmpty || page.next != nil {
                            HStack(spacing: Space.s2) {
                                if !pageStarts.isEmpty {
                                    HeaderPill("Newer entries") {
                                        guard !pageStarts.isEmpty else { return }
                                        pageStarts.removeLast()
                                        Task { await loadPage() }
                                    }
                                }
                                if let next = page.next {
                                    HeaderPill("Older entries") {
                                        pageStarts.append(next)
                                        Task { await loadPage() }
                                    }
                                }
                            }
                        }
                    } else {
                        LoadingCard("Activity", status: "Loading entries")
                    }

                    if hasActivity {
                        HeaderPill("Clear older than 30 days", expands: true) { confirmingClear = true }
                        ExportWarning("text file")
                    }
                    Text("Activity is sealed on your devices and kept until you clear it.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if confirmingClear { clearConfirmation(theme: theme) }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s1 / 2)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(theme.accent.color)
        .task(id: PageRequest(filter: filter, revision: model.activityRevision)) {
            pageStarts = []
            await loadPage(refresh: true)
        }
        .task(id: preparingExport) {
            if preparingExport { await prepareExport() }
        }
        .savesFile(isPresented: $exporting, export.map { SavedFile(contentsOf: $0.url) }, named: "Ask Totality Activity",
                   type: .plainText, onDone: { export = nil })
        .alert("Couldn’t export activity", isPresented: $exportFailed) {
            Button("Try again") { preparingExport = true }
            Button("OK", role: .cancel) {}
        }
    }

    private func loadPage(refresh: Bool = false) async {
        let selectedFilter = filter
        let cursor = pageStarts.last
        let revision = model.activityRevision
        page = nil
        pageFailed = false
        #if DEBUG
        if let sample = Self.debugLog {
            pageFailed = sample.failed
            page = sample.entries.map { AIActivityPage(entries: $0.filter(selectedFilter.includes), next: nil) }
            hasActivity = sample.entries?.isEmpty == false
            return
        }
        #endif
        do {
            let result = try await model.activityPage(before: cursor, including: selectedFilter.includes)
            let anyActivity: Bool
            if refresh, selectedFilter != .all, result.entries.isEmpty {
                anyActivity = try await !model.activityPage().entries.isEmpty
            } else {
                anyActivity = !result.entries.isEmpty
            }
            guard !Task.isCancelled, filter == selectedFilter, pageStarts.last == cursor,
                  revision == model.activityRevision else { return }
            page = result
            if refresh { hasActivity = anyActivity }
        } catch {
            guard !Task.isCancelled, filter == selectedFilter, pageStarts.last == cursor,
                  revision == model.activityRevision else { return }
            pageFailed = true
        }
    }

    private func prepareExport() async {
        defer { preparingExport = false }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("Ask Totality Activity.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try await model.exportActivity(to: url)
            try Task.checkCancellation()
            export = ActivityExport(url: url)
            exporting = true
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if !Task.isCancelled { exportFailed = true }
        }
    }

    private func clearConfirmation(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Clear sealed activity entries older than 30 days?")
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
            HStack(spacing: Space.s2) {
                HeaderPill("Clear entries", isProminent: true) {
                    confirmingClear = false
                    Task { await model.clearActivityOlderThan30Days() }
                }
                HeaderPill("Cancel") { confirmingClear = false }
            }
        }
        .itemCard()
    }

    private func activityRow(_ entry: AIActivityEntry, theme: Theme) -> some View {
        let time = Calendar.current.isDateInToday(entry.date) ? entry.date.formatted(date: .omitted, time: .shortened)
            : Calendar.current.isDateInYesterday(entry.date) ? "Yesterday" : entry.date.formatted(date: .abbreviated, time: .omitted)
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(AISecretRedactor.redact(entry.what))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
            Text([entry.result, time].compactMap(\.self).joined(separator: ", "))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .monospacedDigit()
            if let source = entry.source, model.canOpen(source), let onOpenSource {
                Button("Open \(AISecretRedactor.redact(source.title))") { onOpenSource(source) }
                    .font(Typeface.caption)
                    .buttonStyle(TextPress())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.s3)
        .accessibilityElement(children: .contain)
        .accessibilityHint(entry.moduleName)
    }

    /// The file being saved, deleted once nothing holds it.
    private final class ActivityExport: Sendable {
        let url: URL

        init(url: URL) { self.url = url }

        deinit {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }
}
