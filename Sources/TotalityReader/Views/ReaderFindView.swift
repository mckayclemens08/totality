import SwiftUI
import TotalityUI

/// What one search covers: the whole library, or one folder and what's under it.
struct ReaderFind {
    let library: ReaderLibrary
    let scope: UUID?

    private var inside: Set<UUID>? { scope.map { Set(library.descendants(of: $0).map(\.id)) } }

    func hits(_ found: [ReaderSearchHit]) -> [ReaderSearchHit] {
        guard let inside else { return found }
        return found.filter { inside.contains($0.item.id) }
    }

    /// Folders are found by name, which the search inside text doesn't cover.
    func folders(_ query: String) -> [ReaderItem] {
        let inside = self.inside
        return library.quickMatches(query).filter { $0.kind == .folder && (inside?.contains($0.id) ?? true) }
    }

    /// What's offered before anything is typed.
    var opened: [ReaderItem] {
        let inside = self.inside
        return library.quickMatches("", limit: inside == nil ? 6 : Int.max)
            .filter { $0.kind != .folder && (inside?.contains($0.id) ?? true) }
            .prefix(6).map { $0 }
    }

    /// Newest first, each once, a handful kept.
    static func remembering(_ query: String, in recent: [String]) -> [String] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return recent }
        return Array(([words] + recent.filter { $0.localizedCaseInsensitiveCompare(words) != .orderedSame }).prefix(5))
    }
}

/// Titles and text, on one page. Nothing goes to Google unless its button is pressed.
struct ReaderFindView: View {
    let scope: UUID?
    let model: ReaderModel
    @Binding var path: [ReaderRoute]
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var theme: Theme { .current }
    private var find: ReaderFind { ReaderFind(library: model.library, scope: scope) }
    private var title: String {
        scope.flatMap { id in model.library.folders.first { $0.id == id } }.map { "Find in \($0.displayTitle)" } ?? "Find"
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchBox("Search titles and text", text: Bindable(model).query)
                .focused($focused)
                .onSubmit { remember() }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            results
        }
        .background(Backdrop())
        .pageHeader(onBack: { dismiss() }) {
            ModuleHeader(title, backTitle: "Back", onBack: { dismiss() })
        }
        .task { if !model.isSearching { focused = true } }
    }

    private func remember() {
        model.recentSearches = ReaderFind.remembering(model.query, in: model.recentSearches)
    }

    @ViewBuilder private var results: some View {
        let hits = find.hits(model.hits)
        let files = scope == nil ? model.driveHits : []
        let folders = model.isSearching ? find.folders(model.query) : []
        if !model.isSearching {
            recents
        } else if hits.isEmpty, files.isEmpty, folders.isEmpty, model.searched != model.query {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.searchFailed {
            EmptyCard("Search didn't finish", systemImage: "exclamationmark.magnifyingglass") {
                HeaderPill("Try again") { Task { await model.search() } }
            }
            .statePage()
        } else if hits.isEmpty, files.isEmpty, folders.isEmpty {
            VStack(spacing: Space.s3) {
                EmptyCard("No matches", systemImage: "magnifyingglass")
                searchInsideDrive.padding(.horizontal, Space.s4)
                Spacer(minLength: 0)
            }
        } else {
            List {
                section("Folders", folders.map { ReaderSearchHit(item: $0, snippet: model.library.location(of: $0)) })
                let groups = Dictionary(grouping: hits) { ReaderFilter.searchGroup(for: $0.item) }
                ForEach([ReaderFilter.books, .docs, .articles, .journal], id: \.self) { group in
                    let own = groups[group] ?? []
                    let drive = files.filter { (LibraryEntry.filter(for: $0.entry) ?? .docs) == group }
                    if !own.isEmpty || !drive.isEmpty {
                        ListHeading(group.title)
                        ForEach(Array(own.enumerated()), id: \.element.id) { index, hit in
                            row(hit).glassGroupRow(GlassGroupPosition(index: index, count: own.count + drive.count))
                        }
                        ForEach(Array(drive.enumerated()), id: \.element.entry.id) { index, found in
                            let file = LibraryEntry.driveFile(DriveListedFile(account: found.account, folderID: found.folders.first ?? "", entry: found.entry))
                            // Its folders are read down to it first, so it goes by the search result's own ID.
                            Button {
                                remember()
                                model.requestedDriveHit = DriveSearcher.itemID(found)
                            } label: {
                                ReaderRow(item: file.rowItem, snippet: model.driveDetail(of: file), model: model, isDrive: true)
                            }
                            .buttonStyle(.plain)
                            .glassGroupRow(GlassGroupPosition(index: own.count + index, count: own.count + drive.count))
                        }
                    }
                }
                searchInsideDrive.padding(.top, Space.s2).bareListRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private func section(_ heading: String, _ found: [ReaderSearchHit]) -> some View {
        if !found.isEmpty {
            ListHeading(heading)
            ForEach(Array(found.enumerated()), id: \.element.id) { index, hit in
                row(hit).glassGroupRow(GlassGroupPosition(index: index, count: found.count))
            }
        }
    }

    private func row(_ hit: ReaderSearchHit) -> some View {
        Button {
            remember()
            open(hit.item)
        } label: {
            ReaderRow(item: hit.item, snippet: hit.snippet ?? hit.item.detail,
                      location: hit.item.kind == .folder ? nil : model.library.location(of: hit.item), model: model)
        }
        .buttonStyle(.plain)
    }

    private func open(_ item: ReaderItem) {
        if item.kind == .folder {
            path = model.library.path(to: item.id).map { .folder($0.id) }
        } else {
            path.append(.item(item))
        }
    }

    private var recents: some View {
        let opened = find.opened
        return List {
            if !model.recentSearches.isEmpty {
                ListHeading("Recent searches")
                ForEach(Array(model.recentSearches.enumerated()), id: \.element) { index, words in
                    Button { model.query = words } label: {
                        Label(words, systemImage: "clock").font(Typeface.body).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .glassGroupRow(GlassGroupPosition(index: index, count: model.recentSearches.count))
                }
            }
            section("Recently opened", opened.map { ReaderSearchHit(item: $0, snippet: nil) })
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// Asking Google about what's inside files sends it the words, so it's a choice.
    @ViewBuilder private var searchInsideDrive: some View {
        if scope == nil, !(model.drive?.links ?? []).isEmpty, model.askedGoogle != model.query {
            VStack(spacing: Space.s2) {
                HeaderPill("Search inside Google Drive", expands: true) {
                    Task { await model.searchInsideDrive() }
                }
                Text("Sends your words to Google.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }
}
