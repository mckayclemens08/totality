import SwiftUI
import TotalityCore
import TotalityUI

/// Bookmarks, folder by folder, with history under them.
struct WebLibraryView: View {
    let model: WebModel
    let onClose: () -> Void

    @State private var filter = ""
    @State private var editing: WebBookmark?
    @State private var clearing = false
    @State private var closed: Set<String> = []
    /// Nil unless bookmarks are being picked.
    @State private var picked: Set<UUID>?
    @State private var moving: Move?
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    private struct Move: Identifiable {
        let id = UUID()
        /// Empty when a new folder is being made, and its bookmarks are picked there.
        let bookmarks: [WebBookmark]
    }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Bookmarks", backTitle: "Back", onBack: onClose) {
                HeaderButton("New folder", systemImage: "plus") { moving = Move(bookmarks: []) }
            }
            .keyboardShortcut(.cancelAction)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            RefreshStatusLine(model.refresher)
            list
            if let picked { pickBar(picked) }
            if !model.removing.isEmpty {
                UndoBar(model.removing.count == 1 ? "Deleted “\(model.removing[0].displayTitle)”" : "Deleted \(model.removing.count) bookmarks") {
                    model.undoRemoval()
                }
                .padding(Space.s4)
            }
        }
        .pullsToRefresh(with: model.refresher)
        .background(Backdrop())
        #if os(macOS)
        .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 8)
        #endif
        .onDisappear { Task { await model.commitRemoval() } }
        .sheet(item: $editing) { bookmark in
            WebBookmarkEditor(model: model, bookmark: bookmark) { editing = nil }
        }
        .sheet(item: $moving) { move in
            WebFolderPicker(model: model, moving: move.bookmarks) {
                moving = nil
                picked = nil
            }
        }
        .chatShareSheet(item: $chatShare)
        .confirmationDialog("Clear which history?", isPresented: $clearing, titleVisibility: .visible) {
            ForEach(WebClearing.allCases) { reach in
                Button(reach.label, role: .destructive) { model.clearHistory(reach) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("History and tab pictures from that time leave this device. This can’t be undone.")
        }
    }

    private var list: some View {
        let loose = model.bookmarks.filter { $0.folder.isEmpty }
        let shown = visits
        return List {
            if model.bookmarks.isEmpty {
                EmptyCard("No bookmarks yet", systemImage: "bookmark", detail: "Bookmarks sync between your devices, sealed with your key.")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                SwiftUI.Section {
                    ForEach(model.folders.filter { !$0.isEmpty }, id: \.self) { folder in
                        let inside = model.bookmarks.filter { $0.folder == folder }
                        if !inside.isEmpty {
                            // The folder and what's in it share one card.
                            folderRow(folder, count: inside.count)
                                .glassGroupRow(GlassGroupPosition(index: 0, count: closed.contains(folder) ? 1 : inside.count + 1))
                            if !closed.contains(folder) {
                                ForEach(inside) { bookmark in
                                    let index = inside.firstIndex { $0.id == bookmark.id } ?? 0
                                    bookmarkRow(bookmark, at: GlassGroupPosition(index: index + 1, count: inside.count + 1))
                                }
                                    .onDelete { rows in delete(rows.map { inside[$0] }) }
                            }
                        }
                    }
                    ForEach(loose) { bookmarkRow($0, at: GlassGroupPosition($0, in: loose)) }
                        .onDelete { rows in delete(rows.map { loose[$0] }) }
                }
            }
            SwiftUI.Section {
                if model.history.isEmpty {
                    EmptyCard("No history", systemImage: "clock", detail: "Sealed, and kept only on this device. Private tabs are never kept.")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    SearchBox("Search history", text: $filter)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    ForEach(shown) { visit in
                        row(visit.displayTitle, detail: "\(visit.date.formatted(date: .abbreviated, time: .shortened)), \(visit.url.host() ?? "")", image: nil) {
                            open(visit.url)
                        }
                        .glassGroupRow(GlassGroupPosition(visit, in: shown))
                    }
                    .onDelete { rows in
                        for row in rows { model.forget(shown[row]) }
                    }
                }
            } header: {
                HStack {
                    SectionLabel("History")
                    Spacer(minLength: 0)
                    if !model.history.isEmpty { HeaderPill("Clear") { clearing = true } }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var visits: [WebVisit] {
        let terms = SearchText.terms(in: filter)
        guard !terms.isEmpty else { return model.history }
        return model.history.filter { visit in
            terms.allSatisfy { SearchText.find($0, in: visit.title) != nil || SearchText.find($0, in: visit.url.absoluteString) != nil }
        }
    }

    private func open(_ url: URL) {
        model.open(url)
        onClose()
    }

    private func delete(_ bookmarks: [WebBookmark]) {
        Task { await model.removeWithUndo(bookmarks) }
    }

    private func folderRow(_ folder: String, count: Int) -> some View {
        let theme = Theme.current
        return Button {
            if closed.remove(folder) == nil { closed.insert(folder) }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "folder")
                    .font(Typeface.body)
                    .foregroundStyle(theme.gold.color)
                    .accessibilityHidden(true)
                Text(folder)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(closed.contains(folder) ? "Closed" : "Open")
    }

    private func bookmarkRow(_ bookmark: WebBookmark, at position: GlassGroupPosition) -> some View {
        row(
            bookmark.displayTitle, detail: bookmark.url.host() ?? "",
            image: picked.map { $0.contains(bookmark.id) ? "checkmark.circle.fill" : "circle" } ?? "globe",
            color: picked == nil ? WebSiteArt.color(of: bookmark.url) : nil
        ) {
            if picked == nil {
                open(bookmark.url)
            } else if picked?.remove(bookmark.id) == nil {
                picked?.insert(bookmark.id)
            }
        }
        .glassGroupRow(position)
        .accessibilityAddTraits(picked?.contains(bookmark.id) == true ? .isSelected : [])
        .contextMenu {
            ShareMenuItems(
                link: bookmark.url,
                onChat: WebBookmark.messageShare(for: bookmark.url, isPrivate: false).map { request in { chatShare = request } }
            )
            Button("Select", systemImage: "checkmark.circle") { picked = [bookmark.id] }
            Button("Edit name and address", systemImage: "pencil") { editing = bookmark }
            Button("Move", systemImage: "folder") { moving = Move(bookmarks: [bookmark]) }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { delete([bookmark]) }
        }
    }

    private func pickBar(_ ids: Set<UUID>) -> some View {
        let chosen = model.bookmarks.filter { ids.contains($0.id) }
        return HStack(spacing: Space.s2) {
            HeaderPill("Move", expands: true) {
                if !chosen.isEmpty { moving = Move(bookmarks: chosen) }
            }
            HeaderPill("Delete", expands: true, isDestructive: true) {
                guard !chosen.isEmpty else { return }
                picked = nil
                delete(chosen)
            }
            HeaderPill("Done", expands: true) { picked = nil }
        }
        .padding(Space.s4)
    }

    private func row(_ title: String, detail: String, image: String?, color: Color? = nil, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                if let image, let color {
                    TileIconSquare(image, color: color, size: Space.s7)
                } else if let image {
                    Image(systemName: image)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(title)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Moves bookmarks to a folder. A folder is there once something is in it.
private struct WebFolderPicker: View {
    let model: WebModel
    let moving: [WebBookmark]
    let onClose: () -> Void

    @State private var name = ""
    @State private var picked: Set<UUID> = []

    private var chosen: [WebBookmark] {
        moving.isEmpty ? model.bookmarks.filter { picked.contains($0.id) } : moving
    }

    var body: some View {
        WebSheet(title: moving.isEmpty ? "New folder" : "Move", onClose: onClose) {
            ScrollView {
                VStack(spacing: Space.s3) {
                    TextField("Folder name", text: $name, prompt: .prompt("Folder name"))
                        .font(Typeface.body)
                        .raisedField()
                    HeaderPill(moving.isEmpty ? "Create" : "Move", isProminent: true, expands: true) {
                        if !name.trimmingCharacters(in: .whitespaces).isEmpty, !chosen.isEmpty { move(to: name) }
                    }
                    if moving.isEmpty {
                        ForEach(model.bookmarks) { bookmark in
                            HeaderPill(picked.contains(bookmark.id) ? "✓ \(bookmark.displayTitle)" : bookmark.displayTitle, expands: true) {
                                if picked.remove(bookmark.id) == nil { picked.insert(bookmark.id) }
                            }
                            .accessibilityAddTraits(picked.contains(bookmark.id) ? .isSelected : [])
                        }
                    } else {
                        HeaderPill("No folder", expands: true) { move(to: "") }
                        ForEach(model.folders.filter { !$0.isEmpty }, id: \.self) { folder in
                            HeaderPill(folder, expands: true) { move(to: folder) }
                        }
                    }
                }
                .padding(Space.s4)
            }
        }
    }

    private func move(to folder: String) {
        let chosen = chosen
        Task {
            await model.move(chosen, to: folder)
            onClose()
        }
    }
}

private struct WebBookmarkEditor: View {
    let model: WebModel
    let bookmark: WebBookmark
    let onClose: () -> Void

    @State private var title = ""
    @State private var address = ""
    @State private var folder = ""
    @State private var problem: String?

    var body: some View {
        WebSheet(title: "Edit bookmark", onClose: onClose) {
            VStack(spacing: Space.s3) {
                field("Title", text: $title)
                field("Address", text: $address)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                field("Folder", text: $folder)
                if let problem {
                    Text(problem)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.danger.color)
                }
                HeaderPill("Save", isProminent: true) {
                    Task {
                        if await model.edit(bookmark, title: title, address: address, folder: folder) {
                            onClose()
                        } else {
                            problem = model.notice
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s4)
        }
        .onAppear {
            title = bookmark.title
            address = bookmark.url.absoluteString
            folder = bookmark.folder
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: .prompt(label))
            .font(Typeface.body)
            .raisedField()
    }
}
