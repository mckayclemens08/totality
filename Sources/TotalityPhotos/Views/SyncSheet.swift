#if os(iOS)
import Photos
import PhotosUI
import SwiftUI
import TotalityUI
import UIKit

/// Sync this iPhone: off until turned on, and turning it on is the first time Totality reads the
/// device's library, so the sheet says so before iOS asks.
struct SyncSheet: View {
    let model: PhotosModel
    @Environment(\.dismiss) private var dismiss
    @State private var access = PhotoKitSource.access
    @State private var months: [(id: String, count: Int)] = []
    @State private var pending: Int?

    @State private var newest: (id: String, done: Int, total: Int)?
    @State private var showingMonths = false

    var body: some View {
        let theme = Theme.current
        let record = model.syncRecord ?? SyncRecord()
        PhotoSheetLayout("Back up this iPhone", onClose: { dismiss() }, fits: true) {
            GlassGroup {
                VStack(spacing: 0) {
                    Toggle("Back up photos", isOn: Binding(get: { record.isOn }, set: { on in Task { await turn(on) } }))
                        .disabled(access == .refused && !record.isOn)
                        .padding(.vertical, Space.s2)
                    if record.isOn {
                        RowLine()
                        Toggle("Videos too", isOn: Binding(get: { record.videos }, set: { on in Task { await model.setSyncVideos(on) } }))
                            .padding(.vertical, Space.s2)
                        RowLine()
                        Toggle("On mobile data", isOn: Binding(get: { record.mobileData }, set: { on in Task { await model.setSyncMobileData(on) } }))
                            .padding(.vertical, Space.s2)
                    }
                }
            }
            if !record.isOn {
                note("Turning this on lets Totality read this iPhone's photo library for the first time, to bring in new photos from today on. Each is sealed on the iPhone before it uploads, so the server can't see it. Deleting one here or there never deletes it on the other side. iOS asks first, and you can give access to only some photos.")
            }
            if access == .refused {
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Totality doesn't have access to your photo library.")
                        HeaderPill("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                }
            } else if access == .limited, record.isOn {
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("You gave access to some photos only, so only those sync.")
                        HeaderPill("Choose photos", action: chooseMore)
                    }
                }
            }
            if record.isOn {
                GlassGroup {
                    Button { showingMonths.toggle() } label: {
                        SideBySide(alignment: .firstTextBaseline, spacing: Space.s2) {
                            Text("Earlier photos").frame(maxWidth: .infinity, alignment: .leading)
                            Text(LibrarySync.reachesBack(record).map { "Back to \(Self.name(of: $0))" } ?? "Choose")
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .padding(.vertical, Space.s2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showingMonths ? "Open" : "Closed")
                }
                if showingMonths {
                    if !months.isEmpty {
                        GlassGroup {
                            LazyVStack(spacing: Space.s2) {
                                ForEach(months, id: \.id) { month in
                                    Toggle(isOn: Binding(
                                        get: { record.months.contains(month.id) },
                                        set: { on in Task { await model.setSyncMonth(month.id, included: on) } }
                                    )) {
                                        VStack(alignment: .leading, spacing: Space.s1) {
                                            Text(Self.title(of: month.id))
                                            Text(month.count == 1 ? "1 item" : "\(month.count.formatted()) items")
                                                .font(Typeface.caption)
                                                .foregroundStyle(theme.textSecondary.color)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if let usage = model.usageLine { note(usage) }
                    syncNow
                }
                // What a run left undone, such as a full space or waiting for Wi-Fi.
                let line = model.syncLine.flatMap { model.syncReport?.remaining == 0 && model.syncReport?.cantTake == 0 ? nil : $0 }
                if (newest?.total ?? 0) > 0 || line != nil {
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            if let newest, newest.total > 0 {
                                SideBySide(alignment: .firstTextBaseline, spacing: Space.s2) {
                                    Text(Self.name(of: newest.id)).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(newest.done.formatted()) of \(newest.total.formatted())")
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                                ProgressView(value: Double(newest.done), total: Double(newest.total))
                                    .accessibilityLabel("\(Self.name(of: newest.id)) backed up")
                            }
                            if let line {
                                note(line)
                                if !showingMonths { syncNow }
                            }
                        }
                    }
                }
                note("Encrypted on this iPhone before it’s sent.")
            }
        }
        .underGrabber()
        // Again as a run moves on, so the month's count keeps up.
        .task(id: "\(record.isOn) \(record.videos) \(record.months.count) \(record.synced.count) \(model.syncProgress?.done ?? -1)") {
            access = PhotoKitSource.access
            guard record.isOn else { return }
            months = await model.syncMonths()
            if let month = months.first {
                let progress = await model.syncProgress(of: month.id)
                newest = (month.id, progress.done, progress.total)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var syncNow: some View {
        HeaderPill(model.isSyncing ? "Syncing…" : "Sync now") { Task { await model.runSync() } }
            .disabled(model.isSyncing)
    }

    /// The month alone this year, with the year otherwise.
    static func name(of month: String) -> String {
        let year = Calendar.current.component(.year, from: Date())
        let full = title(of: month)
        return month.hasPrefix("\(year)-") ? full.replacingOccurrences(of: " \(year)", with: "") : full
    }

    private func turn(_ on: Bool) async {
        // With nothing to sync into, as in a sample, iOS is never asked for the library.
        guard model.canSync else { return }
        if on, access == .notAsked { access = await PhotoKitSource.ask() }
        guard !on || access == .full || access == .limited else { return }
        await model.setSync(on: on)
    }

    private func chooseMore() {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        var top = root
        while let shown = top.presentedViewController { top = shown }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in
            Task { @MainActor in
                months = await model.syncMonths()
                await model.runSync()
            }
        }
    }

    static func title(of month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1])) else { return month }
        return date.formatted(.dateTime.month(.wide).year())
    }
}
#endif
