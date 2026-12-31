import SwiftUI
import TotalityCore
import TotalityUI

/// What the Docs page knows about its docs' originals, and the sheet or question that's up.
struct GroupUpdatesState {
    struct Sheet: Identifiable {
        enum Kind { case update(GroupRefresh), versions(UUID), pick }
        let id = UUID()
        let doc: GroupDoc
        let title: String
        let kind: Kind
    }

    /// By doc room: those this person added from their Reader or Drive.
    var remembered: Set<String> = []
    var fromDrive: Set<String> = []
    /// Single-file docs, by room, with the file's place.
    var files: [String: UUID] = [:]
    /// By doc room, once looked at.
    var plans: [String: GroupRefresh] = [:]
    var sheet: Sheet?
    var notice: String?
    /// Asked for from the open doc, so shown once it has closed.
    var next: Sheet?
}

/// "Newer in your Reader", with what would change.
struct GroupNewerCard: View {
    let plan: GroupRefresh
    let update: () -> Void

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(Typeface.title).foregroundStyle(theme.plum.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text("Newer in \(plan.from)").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(plan.counts).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            HeaderPill("Update", primaryText: true, action: update)
        }
        .itemCard()
    }
}

struct GroupUpdateSheet: View {
    let title: String
    let plan: GroupRefresh
    let start: (_ leaving: Set<UUID>, _ removingGone: Bool) async -> String?
    let onClose: () -> Void

    @State private var leaving: Set<UUID> = []
    @State private var removingGone = false
    @State private var asking = false
    @State private var failure: String?
    @State private var working = false

    private var changed: [GroupRefresh.Changed] { plan.changed.filter { !leaving.contains($0.item.id) } }
    private var uploads: Int { changed.count + plan.new.filter { !leaving.contains($0.item.id) }.count }
    private var goneName: String { plan.gone.count == 1 ? Self.short(plan.gone[0].name) : "\(plan.gone.count) files" }
    private var newer: GroupRefresh.Changed? { changed.first { $0.newerBy != nil } }
    private var action: String {
        if uploads > 0 { return "Update \(uploads == 1 ? "1 file" : "\(uploads) files")" }
        return removingGone ? "Remove \(goneName)" : "Update"
    }

    private static func short(_ name: String) -> String { (name as NSString).deletingPathExtension }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    VStack(spacing: 0) {
                        if !plan.changed.isEmpty {
                            link("Changed", plan.changed.map(\.name), "arrow.triangle.2.circlepath", Theme.current.plum.color,
                                 plan.changed.map { ($0.item.id, $0.name) })
                        }
                        if !plan.new.isEmpty {
                            if !plan.changed.isEmpty { RowLine() }
                            link("New", plan.new.map(\.item.filename), "plus", Theme.current.pine.color,
                                 plan.new.map { ($0.item.id, $0.item.filename) })
                        }
                        if !plan.gone.isEmpty {
                            if !plan.changed.isEmpty || !plan.new.isEmpty { RowLine() }
                            row("Gone from \(plan.from)", plan.gone.map(\.name), "trash", Theme.current.textSecondary.color, plan.gone.count)
                        }
                    }
                    .itemCard()
                    if !plan.gone.isEmpty { SwitchRow("Remove \(goneName) here too", isOn: $removingGone).itemCard() }
                    Text("Everyone who can open \(title) will see your new \(uploads == 1 ? "version" : "versions").")
                        .font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
                    if let failure {
                        Text(failure).font(Typeface.callout).foregroundStyle(Theme.current.danger.color)
                    }
                }
                .padding(Space.s4)
            }
            .safeAreaInset(edge: .bottom) {
                HeaderPill(action, isProminent: true, expands: true) {
                    if newer != nil { asking = true } else { Task { await go() } }
                }
                .disabled(working || (uploads == 0 && !removingGone))
                .padding(Space.s4)
            }
            .sheetHeader("Update \(title)", onClose: onClose)
        }
        .halfSheet(.fraction(0.66))
        .confirmationDialog("@\(newer?.newerBy ?? "") put in a newer version. Replace it with yours?",
                            isPresented: $asking, titleVisibility: .visible) {
            Button("Replace with mine") { Task { await go() } }
        }
    }

    private func go() async {
        working = true
        defer { working = false }
        failure = await start(leaving, removingGone)
        if failure == nil { onClose() }
    }

    private func link(_ title: String, _ names: [String], _ icon: String, _ color: Color, _ files: [(UUID, String)]) -> some View {
        NavigationLink {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files, id: \.0) { id, name in
                        SwitchRow(Self.short(name), isOn: Binding(
                            get: { !leaving.contains(id) },
                            set: { if $0 { leaving.remove(id) } else { leaving.insert(id) } }
                        ))
                        if id != files.last?.0 { RowLine() }
                    }
                }
                .itemCard()
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle(title)
        } label: {
            row(title, names, icon, color, files.filter { !leaving.contains($0.0) }.count)
        }
        .buttonStyle(SoftPress())
    }

    private func row(_ title: String, _ names: [String], _ icon: String, _ color: Color, _ count: Int) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: icon).font(Typeface.title).foregroundStyle(color).frame(width: Space.s6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(names.prefix(4).map(Self.short).joined(separator: ", "))
                    .font(Typeface.callout).foregroundStyle(theme.textSecondary.color).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            Text("\(count)").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
        }
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// One row of a file's Versions.
struct GroupVersionRow: Identifiable {
    let id: String
    let title: String
    let detail: String
    /// Nil for the current one.
    let version: GroupFileVersion?

    /// Newest first: the current one, then those replaced within the last 30 days.
    static func rows(
        _ versions: [GroupFileVersion], comments: [Date], own: String?, fromOwn: Set<UUID>, from: String, now: Date
    ) -> [GroupVersionRow] {
        GroupFileVersion.offered(versions, now: now).enumerated().map { index, version in
            let mine = version.author.lowercased() == own?.lowercased()
            var detail = mine ? "You" : version.author
            if index == 0, mine, fromOwn.contains(version.attachment.id) { detail += ", from \(from)" }
            let count = comments.filter { GroupFileVersion.version(of: $0, in: versions)?.id == version.id }.count
            if index > 0, count > 0 { detail += count == 1 ? " · 1 comment" : " · \(count) comments" }
            return GroupVersionRow(
                id: version.id,
                title: index == 0 ? "Now" : version.date.formatted(.dateTime.month(.wide).day().hour().minute()),
                detail: detail, version: index == 0 ? nil : version
            )
        }
    }
}

struct GroupVersionsView: View {
    let title: String
    let load: () async -> [GroupVersionRow]
    /// Nil for someone who can't edit the doc.
    let restore: ((GroupFileVersion) async -> String?)?
    let onClose: () -> Void

    @State private var rows: [GroupVersionRow]?
    @State private var failure: String?
    @State private var working = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Versions", subtitle: title, backTitle: "Back", onBack: onClose) { EmptyView() }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let rows {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                line(row)
                                if row.id != rows.last?.id { RowLine() }
                            }
                        }
                        .itemCard()
                        Text("Older versions can be restored for 30 days.")
                            .font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
                    } else {
                        LoadingCard("Groups", status: "Opening versions")
                    }
                    if let failure { Text(failure).font(Typeface.callout).foregroundStyle(Theme.current.danger.color) }
                }
                .padding(Space.s4)
            }
        }
        .background(Backdrop())
        .task { rows = await load() }
    }

    private func line(_ row: GroupVersionRow) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(row.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(row.detail).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            if let version = row.version, let restore {
                HeaderPill("Restore", primaryText: true) {
                    Task {
                        working = true
                        failure = await restore(version)
                        rows = await load()
                        working = false
                    }
                }
                .disabled(working)
            }
        }
        .padding(.vertical, Space.s2)
    }
}

#if DEBUG
/// The made-up files of the screenshot pages.
enum GroupUpdateSample {
    private static func item(_ name: String) -> ReaderAttachment {
        ReaderAttachment(ref: ContentRef(module: .reader, kind: .file, id: UUID(), keyRef: .crk(objectID: UUID()), preview: .init(title: name)),
                         filename: name, mimeType: "application/pdf", detail: "PDF", byteCount: 1)
    }
    private static var changed: [GroupRefresh.Changed] {
        ["Route notes", "Budget", "Packing"].map { .init(place: UUID(), item: item($0), name: $0, folder: [], expected: UUID(), newerBy: nil) }
    }
    static var writing: ReaderAttachment {
        ReaderAttachment(ref: ContentRef(module: .reader, kind: .note, id: UUID(), keyRef: .crk(objectID: UUID()), preview: .init(title: "Trip plan")),
                         filename: "Trip plan.pdf", mimeType: "application/pdf", detail: "Writing note", byteCount: 1)
    }
    static var folder: GroupRefresh {
        GroupRefresh(room: "", folder: nil, isDrive: false, changed: changed,
                     new: ["Snow report", "Hut photo"].map { .init(item: item($0), folder: []) })
    }
    static var gone: GroupRefresh {
        var plan = folder
        plan.gone = [.init(place: UUID(), name: "Old map")]
        return plan
    }
    static var versions: [GroupVersionRow] {
        func version(_ day: Int, _ hour: Int, _ minute: Int) -> GroupFileVersion {
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? Date()
            return GroupFileVersion(
                attachment: GroupDocAttachment(id: UUID(), filename: "a", byteCount: 1, location: "", keyData: Data(), chunked: false),
                author: "", date: date)
        }
        let older = version(21, 9, 10), oldest = version(14, 16, 32)
        func title(_ v: GroupFileVersion) -> String { v.date.formatted(.dateTime.month(.wide).day().hour().minute()) }
        return [.init(id: "now", title: "Now", detail: "You, from your Reader", version: nil),
                .init(id: older.id, title: title(older), detail: "You · 3 comments", version: older),
                .init(id: oldest.id, title: title(oldest), detail: "Dana", version: oldest)]
    }
}
#endif
