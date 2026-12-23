import SwiftUI
import TotalityCore
import TotalityUI

/// Bookmarks and history.
struct WebLibraryView: View {
    let model: WebModel
    let onClose: () -> Void

    private enum Section: String, CaseIterable, Identifiable {
        case bookmarks = "Bookmarks", history = "History"
        var id: Self { self }
    }

    @State private var section = Section.bookmarks
    @State private var filter = ""
    @State private var editing: WebBookmark?
    @State private var clearing = false
    @State private var bookmarksToRemove: [WebBookmark] = []
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    var body: some View {
        WebSheet(title: section.rawValue, onClose: onClose) {
            VStack(spacing: 0) {
                FilterPills(Section.allCases, selection: $section) { $0.rawValue }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
                RefreshStatusLine(model.refresher)
                switch section {
                case .bookmarks: bookmarks
                case .history: history
                }
            }
            .pullsToRefresh(with: model.refresher)
        }
        .sheet(item: $editing) { bookmark in
            WebBookmarkEditor(model: model, bookmark: bookmark) { editing = nil }
        }
        .chatShareSheet(item: $chatShare)
        .confirmationDialog(
            bookmarksToRemove.count == 1
                ? "Remove bookmark “\(bookmarksToRemove.first?.displayTitle ?? "")”?"
                : "Remove these bookmarks?",
            isPresented: Binding(
                get: { !bookmarksToRemove.isEmpty },
                set: { if !$0 { bookmarksToRemove = [] } }
            ),
            titleVisibility: .visible,
            presenting: bookmarksToRemove
        ) { bookmarks in
            Button(bookmarks.count == 1 ? "Remove bookmark" : "Remove bookmarks", role: .destructive) {
                Task {
                    for bookmark in bookmarks { await model.remove(bookmark) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Clear which history?", isPresented: $clearing, titleVisibility: .visible) {
            ForEach(WebClearing.allCases) { reach in
                Button(reach.label, role: .destructive) { model.clearHistory(reach) }
            }
        }
    }

    @ViewBuilder private var bookmarks: some View {
        if model.bookmarks.isEmpty {
            WebMessage(systemImage: "bookmark", title: "No bookmarks yet", detail: "Bookmarks sync between your devices, sealed with your key.")
        } else {
            List {
                let folders = [""] + model.folders
                ForEach(folders, id: \.self) { folder in
                    let inside = model.bookmarks.filter { $0.folder == folder }
                    if !inside.isEmpty {
                        SwiftUI.Section {
                            ForEach(inside) { bookmark in
                                row(bookmark.displayTitle, url: bookmark.url, image: "bookmark")
                                    .glassGroupRow(GlassGroupPosition(bookmark, in: inside))
                                    .contextMenu {
                                        ShareMenuItems(
                                            link: bookmark.url,
                                            onChat: WebBookmark.messageShare(for: bookmark.url, isPrivate: false).map { request in { chatShare = request } }
                                        )
                                        Button("Edit", systemImage: "pencil") { editing = bookmark }
                                        Divider()
                                        Button("Remove bookmark", systemImage: "bookmark.slash", role: .destructive) {
                                            bookmarksToRemove = [bookmark]
                                        }
                                    }
                            }
                            .onDelete { rows in
                                bookmarksToRemove = rows.map { inside[$0] }
                            }
                        } header: {
                            if !folder.isEmpty { Text(folder).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var visits: [WebVisit] {
        let terms = SearchText.terms(in: filter)
        guard !terms.isEmpty else { return model.history }
        return model.history.filter { visit in
            terms.allSatisfy { SearchText.find($0, in: visit.title) != nil || SearchText.find($0, in: visit.url.absoluteString) != nil }
        }
    }

    @ViewBuilder private var history: some View {
        if model.history.isEmpty {
            WebMessage(systemImage: "clock", title: "No history", detail: "Sealed, and kept only on this device. Private tabs are never kept.")
        } else {
            SearchBox("Search history", text: $filter)
                .padding(Space.s4)
            let shown = visits
            List {
                ForEach(shown) { visit in
                    row(visit.displayTitle, url: visit.url, image: "clock", detail: visit.date.formatted(date: .abbreviated, time: .shortened))
                        .glassGroupRow(GlassGroupPosition(visit, in: shown))
                }
                .onDelete { rows in
                    for row in rows { model.forget(shown[row]) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            HeaderPill("Clear history") { clearing = true }
                .padding(Space.s4)
        }
    }

    private func row(_ title: String, url: URL, image: String, detail: String? = nil) -> some View {
        let theme = Theme.current
        return Button {
            model.open(url)
            onClose()
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: image)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(title)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(detail.map { "\(url.host() ?? "") · \($0)" } ?? url.host() ?? "")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WebBookmarkEditor: View {
    let model: WebModel
    let bookmark: WebBookmark
    let onClose: () -> Void

    @State private var title = ""
    @State private var folder = ""

    var body: some View {
        WebSheet(title: "Edit bookmark", onClose: onClose) {
            VStack(spacing: Space.s3) {
                field("Title", text: $title)
                field("Folder", text: $folder)
                HeaderPill("Save", isProminent: true) {
                    var changed = bookmark
                    changed.title = title
                    changed.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        await model.save(changed)
                        onClose()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s4)
        }
        .onAppear {
            title = bookmark.title
            folder = bookmark.folder
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: .prompt(label))
            .font(Typeface.body)
            .raisedField()
    }
}
