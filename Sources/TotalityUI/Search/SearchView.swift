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
    @State private var model: SearchModel
    @FocusState private var isTyping: Bool
    private let modules: [ModuleEntry]
    private let isHitVisible: (SearchHit) -> Bool
    private let onOpen: (SearchHit) -> Void
    private let onClose: () -> Void
    private let create: SearchCreate?
    private let recents: SearchRecents?

    public init(
        search: UniversalSearch, modules: [ModuleEntry] = ModuleEntry.all,
        isHitVisible: @escaping (SearchHit) -> Bool = { _ in true },
        create: SearchCreate? = nil, recents: SearchRecents? = nil,
        onOpen: @escaping (SearchHit) -> Void, onClose: @escaping () -> Void
    ) {
        _model = State(initialValue: SearchModel(search: search))
        self.create = create
        self.recents = recents
        self.modules = modules
        self.isHitVisible = isHitVisible
        self.onOpen = onOpen
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if let create { createRow(create) }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Backdrop())
        #if os(macOS)
        .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 8)
        #endif
        .onAppear { isTyping = true }
    }

    private var header: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            HeaderButton("Close", systemImage: "xmark", action: onClose)
                .keyboardShortcut(.cancelAction)
            HStack(spacing: Space.s2) {
                Image(systemName: "magnifyingglass")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                TextField("Search", text: $model.query, prompt: .prompt(create == nil ? "Search" : "Search or create"))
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
        .padding(Space.s4)
    }

    @ViewBuilder private var content: some View {
        let results = model.results.filtering(isHitVisible)
        if model.phase == .waiting, let recent = visibleRecents, !recent.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    SectionLabel("Recent")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(recent) { item in recentRow(item) }
                    }
                    .padding(.vertical, Space.s2)
                    .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    Text("Linked Drive folders are searched at Google.")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .padding(.top, Space.s2)
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .scrollDismissesKeyboard(.immediately)
        } else if model.phase == .waiting {
            EmptyCard(
                "Search everything", systemImage: "magnifyingglass",
                detail: "Linked Drive folders are searched at Google."
            )
            .statePage(top: 0)
        } else if results.groups.isEmpty {
            if model.phase == .searching {
                ProgressView()
                    .accessibilityLabel("Searching")
            } else if results.failed.isEmpty {
                EmptyCard(
                    "No matching items", systemImage: "magnifyingglass"
                ) {
                    HeaderPill("Clear search") {
                        model.query = ""
                        isTyping = true
                    }
                }
                .statePage(top: 0)
            } else {
                ProblemCard(
                    "Search didn't finish", systemImage: "exclamationmark.magnifyingglass",
                    detail: missing(results.failed)
                )
                .statePage(top: 0)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.s5) {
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
                        if isHitVisible(hit) { onOpen(hit) }
                    }
                }
            }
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

    private func recentRow(_ item: SearchRecent) -> some View {
        let theme = Theme.current
        let entry = modules.first { $0.id == item.hit.module }
        return Button {
            if isHitVisible(item.hit) { onOpen(item.hit) }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: entry?.systemImage ?? "clock")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s5)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(item.hit.title)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text((entry?.name ?? "Totality") + " · " + Self.when(item.opened))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove from Recent", systemImage: "xmark") { recents?.remove(item.id) }
        }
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
