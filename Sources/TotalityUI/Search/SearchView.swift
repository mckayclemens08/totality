import SwiftUI
import TotalityCore

/// What Search can make from the words typed: a task, a note, or a question for Ask.
public struct SearchCreate {
    public let task: (String) -> Void
    public let note: (String) -> Void
    public let ask: ((String) -> Void)?

    public init(task: @escaping (String) -> Void, note: @escaping (String) -> Void, ask: ((String) -> Void)? = nil) {
        self.task = task
        self.note = note
        self.ask = ask
    }
}

/// Search inside Totality. It opens from the home page, finds things in every module, and hands a
/// tapped result back to the app to open where it lives.
public struct SearchView: View {
    static let fieldPrompt = "Search everything"
    static let emptyDetail = "Linked Drive folders are searched at Google."
    @State private var model: SearchModel
    @State private var visibleResult: String?
    @FocusState private var isTyping: Bool
    private let modules: [ModuleEntry]
    private let isHitVisible: (SearchHit) -> Bool
    private let onOpen: (SearchHit) -> Void
    private let onClose: () -> Void
    private let showsInShell: Bool
    private let create: SearchCreate?
    private let recents: SearchRecents?
    @State private var notice: ToastNotice?
    @State private var undoRecent: (item: SearchRecent, index: Int)?
    @State private var undoCleared: [SearchRecent]?
    @State private var selectedFilter: ModuleID?

    public init(
        model: SearchModel, modules: [ModuleEntry] = ModuleEntry.all,
        isHitVisible: @escaping (SearchHit) -> Bool = { _ in true },
        create: SearchCreate? = nil, recents: SearchRecents? = nil,
        showsInShell: Bool = false,
        onOpen: @escaping (SearchHit) -> Void, onClose: @escaping () -> Void
    ) {
        _model = State(initialValue: model)
        _visibleResult = State(initialValue: model.lastScrollID)
        self.create = create
        self.recents = recents
        self.modules = modules
        self.isHitVisible = isHitVisible
        self.showsInShell = showsInShell
        self.onOpen = onOpen
        self.onClose = onClose
    }

    public init(
        search: UniversalSearch, modules: [ModuleEntry] = ModuleEntry.all,
        isHitVisible: @escaping (SearchHit) -> Bool = { _ in true },
        create: SearchCreate? = nil, recents: SearchRecents? = nil,
        showsInShell: Bool = false,
        onOpen: @escaping (SearchHit) -> Void, onClose: @escaping () -> Void
    ) {
        self.init(
            model: SearchModel(search: search), modules: modules,
            isHitVisible: isHitVisible, create: create, recents: recents,
            showsInShell: showsInShell,
            onOpen: onOpen, onClose: onClose
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if let create, !showsInShell || !typed.isEmpty { createRow(create) }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Backdrop())
        .toastNotice($notice, onUndo: {
            if let undoRecent {
                recents?.restore(undoRecent.item, at: undoRecent.index)
                self.undoRecent = nil
            } else if let undoCleared {
                recents?.restoreAll(undoCleared)
                self.undoCleared = nil
            }
        })
        #if os(macOS)
        .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 8)
        #endif
        .onAppear {
            if !showsInShell && model.query.isEmpty { isTyping = true }
        }
        .onChange(of: model.query) { visibleResult = nil }
    }

    private var header: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            if showsInShell {
                Text("Search")
                    .font(Typeface.hero)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.top, Space.s2)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: Space.s3) {
                if !showsInShell {
                    HeaderButton("Close", systemImage: "xmark", action: onClose)
                        .keyboardShortcut(.cancelAction)
                }
                HStack(spacing: Space.s2) {
                    Image(systemName: "magnifyingglass")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                    TextField("Search", text: $model.query, prompt: .prompt(Self.fieldPrompt))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        #endif
                        .focused($isTyping)
                    if !model.query.isEmpty {
                        Button {
                            model.query = ""
                            isTyping = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .buttonStyle(TextPress())
                        .accessibilityLabel("Clear search")
                    }
                }
                .raisedField()
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s3)
    }

    @ViewBuilder private var content: some View {
        let baseResults = model.results.filtering(isHitVisible)
        let results = Self.filteringResults(baseResults, by: selectedFilter)
        if model.phase == .waiting, let recent = visibleRecents, !recent.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HStack {
                            Text("Recently opened")
                                .font(Typeface.tileName)
                                .foregroundStyle(Theme.current.textSecondary.color)
                            Spacer(minLength: 0)
                            Button("Clear") {
                                guard let recents else { return }
                                undoRecent = nil
                                undoCleared = recents.items
                                recents.clear()
                                Haptics.play(.toggle)
                                notice = ToastNotice(message: "Cleared recent searches", hasUndo: true)
                            }
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(Theme.current.textPrimary.color)
                            .buttonStyle(TextPress())
                        }
                        GlassGroup {
                            ForEach(recent) { item in
                                recentRow(item)
                            }
                        }
                    }
                    if showsInShell {
                        searchFilterPills
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, MainNavBar.height + Space.s6)
            }
            .scrollDismissesKeyboard(.immediately)
        } else if model.phase == .waiting {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if showsInShell {
                        searchFilterPills
                    }
                    Text(Self.emptyDetail)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Space.s2)
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .padding(.bottom, MainNavBar.height + Space.s6)
            }
            .scrollDismissesKeyboard(.immediately)
        } else if results.groups.isEmpty {
            if model.phase == .searching {
                SkeletonList(rows: 4)
                    .padding(.horizontal, Space.s4)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if results.failed.isEmpty {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if showsInShell {
                        searchFilterPills
                            .padding(.horizontal, Space.s4)
                    }
                    EmptyCard(
                        "No matching items", systemImage: "magnifyingglass"
                    ) {
                        HeaderPill(selectedFilter == nil ? "Clear search" : "Show all") {
                            if selectedFilter != nil {
                                selectedFilter = nil
                            } else {
                                model.query = ""
                                isTyping = true
                            }
                        }
                    }
                    .statePage(top: 0)
                }
            } else {
                ProblemCard(
                    "Search didn't finish", systemImage: "exclamationmark.magnifyingglass",
                    detail: missing(results.failed)
                )
                .statePage(top: 0)
            }
        } else {
            let words = model.query
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    if showsInShell {
                        searchFilterPills
                    }
                    if !results.failed.isEmpty {
                        Text(missing(results.failed))
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.textSecondary.color)
                    }
                    ForEach(results.groups) { group in
                        groupView(group)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollPosition(id: $visibleResult, anchor: .top)
            .onChange(of: visibleResult) { _, id in
                model.rememberPosition(id, for: words)
            }
        }
    }

    private func groupView(_ group: SearchResults.Group) -> some View {
        let entry = modules.first { $0.id == group.module }
        return VStack(alignment: .leading, spacing: Space.s2) {
            Label(entry?.name ?? "Results", systemImage: entry?.systemImage ?? "magnifyingglass")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group.hits) { hit in
                    SearchRow(hit: hit, terms: model.terms) {
                        if isHitVisible(hit) {
                            model.lastScrollID = hit.id
                            onOpen(hit)
                        }
                    }
                    .id(hit.id)
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, Space.s2)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
    }

    private var typed: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func createRow(_ create: SearchCreate) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) { createButtons(create) }
            VStack(alignment: .leading, spacing: Space.s2) { createButtons(create) }
        }
        // Past this size the words inside each button break.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.s4)
        .padding(.bottom, Space.s3)
    }

    @ViewBuilder private func createButtons(_ create: SearchCreate) -> some View {
        HeaderPill("Task", systemImage: "plus") { create.task(typed) }
        HeaderPill("Note", systemImage: "plus") { create.note(typed) }
        if let ask = create.ask {
            HeaderPill("Ask", systemImage: "sparkles") { ask(typed) }
        }
    }

    /// Recent items that can still open here.
    private var visibleRecents: [SearchRecent]? {
        recents?.items.filter { isHitVisible($0.hit) }
    }

    private var searchFilterPills: some View {
        let filters: [(String, ModuleID)] = [
            ("Docs", .reader), ("Mail", .mail), ("Photos", .photos), ("People", .contacts), ("Messages", .messages),
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(filters, id: \.1) { title, module in
                    FilterPill(title, isSelected: selectedFilter == module) {
                        selectedFilter = selectedFilter == module ? nil : module
                    }
                }
            }
            .padding(.vertical, Space.s1)
        }
        .clipped()
    }

    static func filteringResults(_ results: SearchResults, by module: ModuleID?) -> SearchResults {
        guard let module else { return results }
        return SearchResults(groups: results.groups.filter { $0.module == module }, failed: results.failed)
    }

    private func recentRow(_ item: SearchRecent) -> some View {
        let theme = Theme.current
        let entry = modules.first { $0.id == item.hit.module }
        let badge = Self.badge(for: item.hit.module, theme: theme)
        return Button {
            if isHitVisible(item.hit) { onOpen(item.hit) }
        } label: {
            HStack(spacing: Space.s3) {
                TileIconSquare(entry?.systemImage ?? badge.icon, color: badge.color, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.hit.title)
                        .font(Typeface.tileRow.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(entry?.name ?? "Totality")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Chevron()
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .standardRowActions(
            trailing: [
                RowAction("Remove", systemImage: "xmark", role: .destructive) {
                    removeRecent(item)
                }
            ]
        )
    }

    private static func badge(for module: ModuleID, theme: Theme) -> (icon: String, color: Color) {
        switch module {
        case .reader: ("book", theme.pine.color)
        case .mail: ("envelope", theme.blue.color)
        case .hiking: ("figure.hiking", theme.pine.color)
        case .tasks: ("tablecells", theme.gold.color)
        case .photos: ("photo.on.rectangle", theme.gold.color)
        case .contacts: ("person.crop.circle", theme.plum.color)
        case .messages: ("bubble.left", theme.blue.color)
        default: ("magnifyingglass", theme.textSecondary.color)
        }
    }

    private func removeRecent(_ item: SearchRecent) {
        guard let recents else { return }
        let idx = recents.items.firstIndex(where: { $0.id == item.id }) ?? 0
        undoCleared = nil
        undoRecent = (item, idx)
        recents.remove(item.id)
        Haptics.play(.drop)
        notice = ToastNotice(message: "Removed from Recent", hasUndo: true)
    }

    /// "Today", "Yesterday", a weekday within the week, then a short date.
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func missing(_ failed: [ModuleID]) -> String {
        let names = failed.map { id in modules.first { $0.id == id }?.name ?? "A module" }
        return "\(names.formatted(.list(type: .and))) couldn't be searched, so results may be missing."
    }
}

private struct SearchRow: View {
    let hit: SearchHit
    let terms: [String]
    let onOpen: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(highlighted(hit.title, in: Typeface.callout))
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                if let detail = hit.detail, !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                if let snippet = hit.snippet, !snippet.isEmpty {
                    Text(highlighted(InlineMarkdown.plain(snippet), in: Typeface.caption))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func highlighted(_ text: String, in font: Font) -> AttributedString {
        var attributed = AttributedString(text)
        for match in SearchText.matches(of: terms, in: text) {
            guard let range = Range(match, in: attributed) else { continue }
            attributed[range].font = font.weight(.bold)
            attributed[range].foregroundColor = Theme.current.textPrimary.color
        }
        return attributed
    }
}
