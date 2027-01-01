import SwiftUI
import TotalityCore
import TotalityUI

/// Picks a doc to link to. The link names its title, as `[[Title]]`.
struct DocLinkPicker: View {
    let docs: [ReaderItem]
    var folders: [ReaderItem] = []
    let onPick: (String) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var linkable: [ReaderItem] {
        docs.filter { $0.kind == .note && WikiLinks.linkable($0.title) }
    }

    private var duplicateKeys: Set<String> {
        WikiLinks.duplicateTitleKeys(in: linkable)
    }

    private var shown: [ReaderItem] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return linkable }
        return linkable.filter { doc in terms.allSatisfy { SearchText.find($0, in: doc.title) != nil } }
    }

    var body: some View {
        let theme = Theme.current
        let duplicates = duplicateKeys
        let shown = self.shown
        NavigationStack {
            VStack(spacing: 0) {
                if linkable.isEmpty {
                    ReaderMessage(
                        systemImage: "doc.text",
                        title: "No other titled docs yet"
                    )
                } else {
                    SearchBox("Doc title", text: $query)
                        .padding([.horizontal, .top], Space.s4)
                    if shown.isEmpty {
                        ReaderMessage(systemImage: "magnifyingglass", title: "No matches")
                    } else {
                        List(shown) { doc in
                            let isDuplicate = duplicates.contains(WikiLinks.titleKey(doc.title))
                            let folderName = WikiLinks.folderLabel(for: doc, folders: folders)
                            Button {
                                onPick(doc.title)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    HStack(spacing: Space.s2) {
                                        Text(doc.title)
                                            .font(Typeface.body)
                                            .foregroundStyle(theme.textPrimary.color)
                                            .lineLimit(2)
                                        if isDuplicate {
                                            Text(folderName ?? "Root")
                                                .font(Typeface.micro)
                                                .foregroundStyle(theme.accent.color)
                                                .padding(.horizontal, Space.s2)
                                                .padding(.vertical, Space.s1)
                                                .background(theme.highlight.color, in: Capsule())
                                        }
                                    }
                                    Text(subtitle(for: doc, folderName: isDuplicate ? nil : folderName))
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            .glassGroupRow(GlassGroupPosition(doc, in: shown))
                        }
                        .contentMargins(.top, Space.s4, for: .scrollContent)
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .background(Backdrop())
            .sheetHeader("Link to a doc", close: "Cancel", onClose: { dismiss() })
        }
    }

    private func subtitle(for doc: ReaderItem, folderName: String?) -> String {
        let date = doc.updatedAt.formatted(date: .abbreviated, time: .omitted)
        guard let folderName, !folderName.isEmpty else { return date }
        return "\(folderName) · \(date)"
    }
}

/// The docs whose links lead to this one, each with the words around its link.
struct BacklinksSheet: View {
    let item: ReaderItem
    let model: ReaderModel

    private enum Phase {
        case loading
        case loaded([WikiLinks.Backlink])
        case failed
    }

    @State private var phase = Phase.loading
    @State private var showsTags = false
    @Environment(\.dismiss) private var dismiss

    private var duplicateSiblings: [ReaderItem] {
        model.duplicateTitleSiblings(of: item)
    }

    var body: some View {
        let theme = Theme.current
        let siblings = duplicateSiblings
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView("Looking through your docs")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    ReaderMessage(
                        systemImage: "exclamationmark.triangle",
                        title: "Links couldn't be checked",
                        detail: "Some docs didn't open. Try again in a moment."
                    )
                case .loaded(let links) where links.isEmpty && siblings.isEmpty:
                    ReaderMessage(
                        systemImage: "link",
                        title: "Nothing links here yet"
                    )
                case .loaded(let links):
                    List {
                        if !siblings.isEmpty {
                            Group {
                                ListHeading("Same-titled docs")
                                ForEach(siblings) { sibling in
                                    Button {
                                        model.linkedItem = sibling.id
                                        dismiss()
                                    } label: {
                                        VStack(alignment: .leading, spacing: Space.s1) {
                                            Text(sibling.displayTitle)
                                                .font(Typeface.callout)
                                                .foregroundStyle(theme.textPrimary.color)
                                            Text(disambiguationDetail(for: sibling))
                                                .font(Typeface.caption)
                                                .foregroundStyle(theme.textSecondary.color)
                                        }
                                    }
                                    .glassGroupRow(GlassGroupPosition(sibling, in: siblings))
                                }
                                ListNote("Links resolve to a doc in the same folder first, then the newest.")
                            }
                        }
                        if links.isEmpty {
                            Group {
                                Text("Nothing links to this copy yet.")
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .bareListRow()
                            }
                        } else {
                            Group {
                                if !siblings.isEmpty { ListHeading("Linked from") }
                                ForEach(links) { link in
                                    Button {
                                        model.linkedItem = link.item.id
                                        dismiss()
                                    } label: {
                                        BacklinkRow(link: link)
                                    }
                                    .glassGroupRow(GlassGroupPosition(link, in: links))
                                }
                            }
                        }
                    }
                    .contentMargins(.top, siblings.isEmpty ? (links.isEmpty ? Space.s3 : Space.s4) : 0, for: .scrollContent)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Backdrop())
            .sheetHeader("Linked from", close: "Done", onClose: { dismiss() }) {
                HeaderPill("Tags", systemImage: "number") { showsTags = true }
            }
            .sheet(isPresented: $showsTags) {
                TagBrowserSheet(model: model, currentItem: item)
            }
        }
        .task {
            do {
                phase = .loaded(try await model.indexedBacklinks(to: item.id))
            } catch is CancellationError {
                // The sheet closed first.
            } catch {
                phase = .failed
            }
        }
    }

    private func disambiguationDetail(for sibling: ReaderItem) -> String {
        let folder = WikiLinks.folderLabel(for: sibling, folders: model.library.folders) ?? "Root"
        return "\(folder) · updated \(sibling.updatedAt.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// Browse every `#tag` across docs and jump to any matching doc.
struct TagBrowserSheet: View {
    let model: ReaderModel
    var currentItem: ReaderItem? = nil
    /// The tag the list opens on; the first one otherwise.
    var startTag: String? = nil

    private enum Phase {
        case loading
        case loaded([NoteLinkIndex.TagSummary])
        case failed
    }

    @State private var phase = Phase.loading
    @State private var query = ""
    @State private var selectedTagKey: String?
    @Environment(\.dismiss) private var dismiss

    private func filteredTags(_ all: [NoteLinkIndex.TagSummary]) -> [NoteLinkIndex.TagSummary] {
        let clean = WikiLinks.tagKey(query)
        guard !clean.isEmpty else { return all }
        return all.filter { $0.key.contains(clean) }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView("Indexing tags")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    ReaderMessage(
                        systemImage: "exclamationmark.triangle",
                        title: "Tags couldn't be loaded",
                        detail: "Some docs didn't open. Try again in a moment."
                    )
                case .loaded(let all) where all.isEmpty:
                    ReaderMessage(
                        systemImage: "number",
                        title: "No tags yet"
                    )
                case .loaded(let all):
                    let shown = filteredTags(all)
                    let active = shown.first { $0.key == selectedTagKey } ?? shown.first
                    VStack(spacing: 0) {
                        SearchBox("Filter tags", text: $query)
                            .padding([.horizontal, .top], Space.s4)
                        if shown.isEmpty {
                            ReaderMessage(systemImage: "magnifyingglass", title: "No matching tags")
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: Space.s2) {
                                    ForEach(shown) { tag in
                                        let isSelected = active?.key == tag.key
                                        Button {
                                            selectedTagKey = tag.key
                                        } label: {
                                            HStack(spacing: Space.s1) {
                                                Text("#\(tag.displayName)")
                                                    .font(Typeface.callout.weight(.medium))
                                                Text("\(tag.count)")
                                                    .font(Typeface.micro)
                                                    .foregroundStyle(isSelected ? theme.accent.color : theme.textSecondary.color)
                                            }
                                            .foregroundStyle(isSelected ? theme.accent.color : theme.textPrimary.color)
                                            .padding(.horizontal, Space.s3)
                                            .padding(.vertical, Space.s2)
                                            .toggleSurface(isSelected, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                                    }
                                }
                                .padding(.horizontal, Space.s4)
                                .padding(.vertical, Space.s1)
                                .padding(.top, Space.s2)
                            }
                            if let active {
                                let duplicates = WikiLinks.duplicateTitleKeys(in: active.items)
                                List(active.items) { doc in
                                    let isCurrent = doc.id == currentItem?.id
                                    let folderName = WikiLinks.folderLabel(for: doc, folders: model.library.folders)
                                    Button {
                                        if !isCurrent { model.linkedItem = doc.id }
                                        dismiss()
                                    } label: {
                                        VStack(alignment: .leading, spacing: Space.s1) {
                                            HStack(spacing: Space.s2) {
                                                Text(doc.displayTitle)
                                                    .font(Typeface.headline)
                                                    .foregroundStyle(isCurrent ? theme.accent.color : theme.textPrimary.color)
                                                if isCurrent {
                                                    Text("Current")
                                                        .font(Typeface.micro)
                                                        .foregroundStyle(theme.accent.color)
                                                        .padding(.horizontal, Space.s2)
                                                        .padding(.vertical, Space.s1)
                                                        .background(theme.highlight.color, in: Capsule())
                                                } else if duplicates.contains(WikiLinks.titleKey(doc.title)) {
                                                    Text(folderName ?? "Root")
                                                        .font(Typeface.micro)
                                                        .foregroundStyle(theme.textSecondary.color)
                                                        .padding(.horizontal, Space.s2)
                                                        .padding(.vertical, Space.s1)
                                                        .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                                                }
                                            }
                                            Text(docSubtitle(doc, folderName: folderName))
                                                .font(Typeface.caption)
                                                .foregroundStyle(theme.textSecondary.color)
                                        }
                                    }
                                    .glassGroupRow(GlassGroupPosition(doc, in: active.items))
                                }
                                .contentMargins(.top, Space.s3, for: .scrollContent)
                                .listStyle(.plain)
                                .scrollContentBackground(.hidden)
                            }
                        }
                    }
                }
            }
            .background(Backdrop())
            .sheetHeader("Tags", close: "Done", onClose: { dismiss() })
        }
        .task {
            do {
                let loaded = try await model.allTags()
                phase = .loaded(loaded)
                if selectedTagKey == nil { selectedTagKey = startTag ?? loaded.first?.key }
            } catch is CancellationError {
                // Sheet closed before loading completed.
            } catch {
                phase = .failed
            }
        }
    }

    private func docSubtitle(_ doc: ReaderItem, folderName: String?) -> String {
        let date = doc.updatedAt.formatted(date: .abbreviated, time: .omitted)
        guard let folderName, !folderName.isEmpty else { return date }
        return "\(folderName) · \(date)"
    }
}

/// A doc's earlier versions on this device. One can be read, and put back.
struct VersionHistorySheet: View {
    let item: ReaderItem
    let model: ReaderModel
    /// Called after a version is put back, so the open editor can load it.
    let onRestored: () async -> Void

    private enum Phase {
        case loading
        case loaded([DocVersion])
        case failed
    }

    @State private var phase = Phase.loading
    @State private var shown: DocVersion?
    @State private var restoring: DocVersion?
    @State private var restoreFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    ReaderMessage(
                        systemImage: "lock.slash",
                        title: "Versions didn't open",
                        detail: "They may have been damaged, or made under another key."
                    )
                case .loaded(let versions) where versions.isEmpty:
                    ReaderMessage(
                        systemImage: "clock.arrow.circlepath",
                        title: "No earlier versions yet",
                        detail: "Versions are sealed and sync across your devices."
                    )
                case .loaded(let versions):
                    List {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("Now").font(Typeface.headline)
                            Text("You").font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        }
                        .glassGroupRow(.first)
                        ForEach(versions) { version in
                            HStack(spacing: Space.s2) {
                                Button { shown = version } label: {
                                    VersionRow(version: version, current: item)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                HeaderPill("Restore") { restoring = version }
                            }
                            .glassGroupRow(version.id == versions.last?.id ? .last : .middle)
                        }
                        ListNote("Versions are sealed and sync across your devices. Recent ones are all here. Further back, fewer are kept.")
                    }
                    .contentMargins(.top, Space.s4, for: .scrollContent)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop())
            .safeAreaInset(edge: .top) {
                ModuleHeader("Versions", backTitle: "Back", onBack: { dismiss() }) { EmptyView() }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
            }
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(item: $shown) { version in
                VersionView(item: item, version: version, model: model) {
                    await onRestored()
                    dismiss()
                }
            }
            .confirmationDialog(
                "Restore this version?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                titleVisibility: .visible, presenting: restoring
            ) { version in
                Button("Restore") {
                    Task {
                        if await model.restoreVersion(version, of: item.id) {
                            await onRestored()
                            dismiss()
                        } else {
                            restoreFailed = true
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("What the doc says now is kept as a version first.")
            }
            .alert("That version couldn't be restored", isPresented: $restoreFailed) {
                Button("OK", role: .cancel) {}
            }
        }
        .task {
            do {
                phase = .loaded(try await model.versions(of: item.id))
            } catch {
                phase = .failed
            }
        }
    }

    static func detail(_ version: DocVersion, current: ReaderItem) -> String {
        var parts = [version.author.flatMap { $0.isEmpty ? nil : $0 } ?? "You"]
        if version.title != current.title && !version.title.isEmpty { parts.append("titled \(version.title)") }
        return parts.joined(separator: " · ")
    }
}

/// A doc that links here, with the words around its first link.
struct BacklinkRow: View {
    let link: WikiLinks.Backlink

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(link.item.displayTitle)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            if !link.snippet.isEmpty {
                Text(link.snippet)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(3)
            }
            if link.count > 1 {
                Text("\(link.count) links")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }
}

/// When a version was kept, and how long it was.
struct VersionRow: View {
    let version: DocVersion
    let current: ReaderItem

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(VersionDate.label(version.savedAt))
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(VersionHistorySheet.detail(version, current: current))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }
}

/// One version's words, as they'll read, with the choice to put it back.
private struct VersionView: View {
    let item: ReaderItem
    let version: DocVersion
    let model: ReaderModel
    let onRestored: () async -> Void

    @State private var text: String?
    @State private var failed = false
    @State private var confirming = false
    @State private var restoring = false

    var body: some View {
        let theme = Theme.current
        Group {
            if failed {
                ReaderMessage(systemImage: "lock.slash", title: "This version didn't open", detail: "It may have been damaged.")
            } else if let text {
                ScrollView {
                    Text(MarkdownText.plainText(text))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.s4)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Backdrop())
        .pushedHeader(version.savedAt.formatted(date: .abbreviated, time: .shortened)) {
            HeaderPill("Restore", isProminent: true) { confirming = true }
                .disabled(text == nil || restoring)
        }
        .confirmationDialog("Restore this version?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Restore") {
                restoring = true
                Task {
                    if await model.restoreVersion(version, of: item.id) { await onRestored() }
                    restoring = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The doc goes back to these words. What it says now is kept as a version first, so you can come back to it.")
        }
        .task {
            do {
                text = try await model.versionText(version, of: item.id)
            } catch {
                failed = true
            }
        }
    }
}
