import SwiftUI
import CoreTransferable
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// The sealed record of reads, proposal outcomes, and grant changes.
public struct AIActivityView: View {
    public enum Filter: String, CaseIterable, Hashable, Sendable {
        case reads = "Reads"
        case changes = "Changes"
        case all = "All"

        func includes(_ entry: AIActivityEntry) -> Bool {
            switch self {
            case .reads: entry.kind == .read
            case .changes: entry.kind != .read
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
            ModuleHeader("Activity", backTitle: "Back to Ask Totality", onBack: onDone)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metric.tileGap) {
                    Text("What Ask read and changed.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)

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
                        ForEach(page.entries) { activityRow($0, theme: theme) }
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

                    Text("Activity is sealed on your devices and kept until you clear it.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s2) { activityControls }
                        VStack(alignment: .leading, spacing: Space.s2) { activityControls }
                    }
                    if confirmingClear { clearConfirmation(theme: theme) }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s1)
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
        .fileExporter(isPresented: $exporting, item: export, contentTypes: [.plainText],
                      defaultFilename: "Ask Totality Activity") { result in
            export = nil
            if case .failure = result { exportFailed = true }
        } onCancellation: {
            export = nil
        }
        .alert("Couldn’t export activity", isPresented: $exportFailed) {}
    }

    @ViewBuilder private var activityControls: some View {
        HeaderPill("Clear older than 30 days") { confirmingClear = true }
            .disabled(!hasActivity)
        HeaderPill("Export activity") {
            preparingExport = true
        }
        .disabled(!hasActivity || preparingExport || exporting)
    }

    private func loadPage(refresh: Bool = false) async {
        let selectedFilter = filter
        let cursor = pageStarts.last
        let revision = model.activityRevision
        page = nil
        pageFailed = false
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
        HStack(alignment: .top, spacing: Space.s2) {
            Image(systemName: entry.module.flatMap { module in
                ModuleEntry.all.first { $0.id == module }?.systemImage
            } ?? "gearshape")
            .font(Typeface.callout)
            .foregroundStyle(theme.textSecondary.color)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s1) {
                Text(AISecretRedactor.redact(entry.what))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text([entry.moduleName, entry.result ?? entry.kind.rawValue].joined(separator: " · "))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                if let source = entry.source, model.canOpen(source), let onOpenSource {
                    Button("Open \(AISecretRedactor.redact(source.title))") { onOpenSource(source) }
                        .font(Typeface.caption)
                }
            }
            Spacer(minLength: 0)
            Text(entry.date.formatted(date: Calendar.current.isDateInToday(entry.date) ? .omitted : .abbreviated,
                                      time: Calendar.current.isDateInToday(entry.date) ? .shortened : .omitted))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .monospacedDigit()
        }
        .itemCard()
    }

    private final class ActivityExport: Transferable, Sendable {
        let url: URL

        init(url: URL) { self.url = url }

        deinit {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(exportedContentType: .plainText) { SentTransferredFile($0.url) }
        }
    }
}
