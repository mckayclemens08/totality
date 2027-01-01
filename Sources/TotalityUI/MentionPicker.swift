import SwiftUI
import TotalityCore

/// One of your own things that can be mentioned: a doc, a list, an event.
public struct MentionItem: Hashable, Sendable, Identifiable {
    public let mention: Mention
    /// The quiet line under the title, such as the module or the group it's in.
    public let detail: String
    public var id: String { mention.token }
    var isTask: Bool {
        if case .item(.tasks, _, _, _) = mention { return true }
        return false
    }
    var isEvent: Bool {
        if case .item(.calendar, _, _, _) = mention { return true }
        return false
    }

    public init(mention: Mention, detail: String) {
        self.mention = mention
        self.detail = detail
    }
}

/// What `@` looks through, read once and kept, so a letter typed only filters what's already here.
public actor MentionShelf {
    /// How old the list may get before it's read again, behind the one already showing.
    static let freshFor = Duration.seconds(10)
    static let perKind = 3

    private var owner: String?
    private var kept: [MentionItem]?
    private var readAt: ContinuousClock.Instant?
    private var reading: Task<[MentionItem], Never>?

    public init() {}

    /// `owner` is the signed-in account: another one never sees this one's names.
    public func matching(
        _ typed: String, owner: String, read: @escaping @Sendable () async -> [MentionItem]
    ) async -> [MentionItem] {
        if owner != self.owner {
            self.owner = owner
            kept = nil
            readAt = nil
            reading = nil
        }
        let old = readAt.map { ContinuousClock.now - $0 > Self.freshFor } ?? true
        if old, reading == nil {
            // A cold picker is waiting on this read. A refresh already has names to show.
            let task = Task(priority: kept == nil ? .userInitiated : nil) { await read() }
            reading = task
            if kept != nil {
                Task {
                    let found = await task.value
                    self.keep(found, from: task)
                }
            }
        }
        if let kept { return Self.matches(typed, in: kept) }
        guard let task = reading else { return [] }
        let found = await task.value
        keep(found, from: task)
        return self.owner == owner ? Self.matches(typed, in: found) : []
    }

    private func keep(_ found: [MentionItem], from task: Task<[MentionItem], Never>) {
        guard reading == task else { return }
        kept = found
        readAt = .now
        reading = nil
    }

    /// A few of each kind, so a hundred docs don't push every task and event off the list.
    public static func matches(_ typed: String, in items: [MentionItem]) -> [MentionItem] {
        var taken: [Int: Int] = [:]
        var found: [MentionItem] = []
        for item in items {
            let kind = item.isTask ? 1 : item.isEvent ? 2 : 0
            guard taken[kind, default: 0] < perKind, item.mention.shown.localizedCaseInsensitiveContains(typed) else { continue }
            taken[kind, default: 0] += 1
            found.append(item)
            if found.count == perKind * 3 { break }
        }
        return found
    }
}

/// Who and what the `@` picker offers. The app sets it from the `ModuleRegistry`; modules only read it,
/// so none of them imports another to find a person or a doc.
public struct MentionSuggestions: Sendable {
    public var people: @Sendable (String) async -> [ProfileSuggestion]
    public var items: @Sendable (String) async -> [MentionItem]
    /// A person's name for plain text, such as mail: from your contacts, or nil.
    public var name: @Sendable (String) async -> String?

    public init(people: @escaping @Sendable (String) async -> [ProfileSuggestion],
                items: @escaping @Sendable (String) async -> [MentionItem] = { _ in [] },
                name: @escaping @Sendable (String) async -> String? = { _ in nil }) {
        self.people = people
        self.items = items
        self.name = name
    }
}

/// Shares one of your Reader notes with people (Totality usernames), so they can open it. The app sets it;
/// the text that comes back is the share card to send in the chat.
public struct MentionSharing: Sendable {
    public var share: @MainActor @Sendable (Mention, [String], SharedRole) async -> String?

    public init(share: @escaping @MainActor @Sendable (Mention, [String], SharedRole) async -> String?) {
        self.share = share
    }
}

extension EnvironmentValues {
    /// Set once, near the top of the app. Without it the picker offers dates only.
    @Entry public var mentionSuggestions: MentionSuggestions? = nil
    /// What tapping a mention does. Without it, mentions are drawn but don't open anything.
    @Entry public var openMention: (@MainActor (Mention) -> Void)? = nil
    /// How a mentioned doc gets shared from a chat. Without it, the "can't open" sheet isn't offered.
    @Entry public var mentionSharing: MentionSharing? = nil
}

extension MentionText {
    /// The text with each mention drawn strong and tappable. `linking` marks up the words between them,
    /// such as web links.
    public static func attributed(_ text: String, linking: (String) -> AttributedString = { AttributedString($0) }) -> AttributedString {
        var result = AttributedString()
        for segment in parse(text) {
            switch segment {
            case .text(let words):
                result += linking(words)
            case .mention(let mention):
                var part = AttributedString(mention.shown)
                part.link = mention.url
                part.inlinePresentationIntent = .stronglyEmphasized
                result += part
            }
        }
        return result
    }
}

/// The list that comes up while an `@` is being typed: people first, then your things, then dates. Picking
/// one hands back the mention; what's typed stays as plain text if nothing is picked.
public struct MentionPicker: View {
    let query: String
    let onPick: (Mention) -> Void
    /// For words other people read, such as a post: naming a private doc there would show its title to all.
    var peopleOnly = false
    var now: () -> Date = Date.init

    @Environment(\.mentionSuggestions) private var source
    @State private var people: [ProfileSuggestion] = []
    @State private var items: [MentionItem] = []
    @State private var looked = false

    public init(query: String, peopleOnly: Bool = false, onPick: @escaping (Mention) -> Void) {
        self.query = query
        self.peopleOnly = peopleOnly
        self.onPick = onPick
    }

    private var dates: [Mention] { peopleOnly ? [] : MentionText.dates(for: query, now: now()) }

    public var body: some View {
        let theme = Theme.current
        let nothing = looked && people.isEmpty && items.isEmpty && dates.isEmpty
        ScrollView {
        VStack(alignment: .leading, spacing: Space.s2) {
            if nothing {
                Text(query.isEmpty ? (peopleOnly ? "Type a name." : "Type a name, a doc or a day.") : "No one matches “@\(query)”. It stays as text.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s1)
            }
            if !people.isEmpty {
                section("People")
                ForEach(people.prefix(4)) { person in
                    row(title: person.displayName ?? "@\(person.handle)", detail: "@\(person.handle)", symbol: nil, handle: person.handle) {
                        onPick(.person(handle: person.handle))
                    }
                }
            }
            let tasks = items.filter(\.isTask), events = items.filter(\.isEvent)
            let docs = items.filter { !$0.isTask && !$0.isEvent }
            if !docs.isEmpty {
                section("Docs")
                ForEach(docs) { item in
                    row(title: item.mention.shown, detail: item.detail, symbol: "doc.text") { onPick(item.mention) }
                }
            }
            if !tasks.isEmpty {
                section("Tasks")
                ForEach(tasks) { item in
                    row(title: item.mention.shown, detail: item.detail, symbol: "checkmark.circle") { onPick(item.mention) }
                }
            }
            if !events.isEmpty {
                section("Events")
                ForEach(events) { item in
                    row(title: item.mention.shown, detail: item.detail, symbol: "calendar") { onPick(item.mention) }
                }
            }
            if !dates.isEmpty {
                section("Dates")
                ForEach(dates, id: \.self) { date in
                    row(title: date.shown, detail: "A reminder for you", symbol: "calendar") { onPick(date) }
                }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Space.s8 * 4)
        .fixedSize(horizontal: false, vertical: true)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .task(id: query) { await look() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mention suggestions")
    }

    private func look() async {
        // What was found for the earlier words goes at once, so a quick tap can't pick it for new ones.
        people = []
        items = []
        looked = false
        // Everything looked through is on this phone, so there's no wait for the typing to rest.
        let typed = query
        async let foundPeople = typed.isEmpty ? [] : (source?.people(typed) ?? [])
        async let foundItems = peopleOnly || typed.count < 2 ? [] : (source?.items(typed) ?? [])
        let (somePeople, someItems) = await (foundPeople, foundItems)
        guard !Task.isCancelled else { return }
        people = somePeople
        items = someItems
        looked = true
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased())
            .font(Typeface.micro)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
            .padding(.top, Space.s1)
    }

    private func row(title: String, detail: String, symbol: String?, handle: String? = nil, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                if let handle {
                    MemberFace(handle, diameter: Space.s6, opens: false)
                } else if let symbol {
                    Image(systemName: symbol).font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: Space.s6, height: Space.s6)
                        .neumorphic(.raised, in: Circle())
                }
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(title).font(Typeface.callout).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                    Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A text field that takes `@` mentions. The saved text keeps full mentions; while editing, the field shows
/// each as its short `@[Title]` form, and the `@` picker comes up above it. Any module's notes or comments
/// use it the same way, without knowing how mentions are stored.
public struct MentionEditor<Field: View>: View {
    @Binding private var text: String
    private let active: Bool
    private let peopleOnly: Bool
    private let field: (Binding<String>) -> Field
    /// Picks made while editing, before the text holds them.
    @State private var extra: [PickedMention] = []

    /// `active` is whether the field is being edited; the picker shows only then.
    public init(text: Binding<String>, active: Bool, peopleOnly: Bool = false, @ViewBuilder field: @escaping (Binding<String>) -> Field) {
        _text = text
        self.active = active
        self.peopleOnly = peopleOnly
        self.field = field
    }

    public var body: some View {
        // Someone's name is saved as it reads, so there's nothing to fold away or bring back.
        if peopleOnly {
            VStack(alignment: .leading, spacing: Space.s2) {
                if active, let typed = MentionText.typing(text) {
                    MentionPicker(query: typed, peopleOnly: true) { text = MentionText.picking($0, into: text).text }
                }
                field($text)
            }
        } else {
            editor
        }
    }

    @ViewBuilder private var editor: some View {
        let collapsed = MentionText.collapse(text)
        let shown = Binding<String>(
            get: { MentionText.collapse(text).shown },
            set: { new in
                // A pick whose words were deleted is forgotten, so typing them again by hand stays plain.
                extra.removeAll { !new.contains($0.shown) }
                let picks = MentionText.collapse(text).picks + extra
                text = MentionText.expand(new, picked: picks)
            }
        )
        VStack(alignment: .leading, spacing: Space.s2) {
            if active, let typed = MentionText.typing(collapsed.shown) {
                MentionPicker(query: typed) { mention in
                    let picks = collapsed.picks + extra
                    let (newShown, pick) = MentionText.picking(mention, into: collapsed.shown, picked: picks)
                    extra.append(pick)
                    text = MentionText.expand(newShown, picked: picks + [pick])
                }
            }
            field(shown)
        }
    }
}

/// Before a message that mentions your doc goes to people who can't open it: share it with them, or send the
/// mention as it is. Roles are Reader's own: Can edit, or Can view.
public struct MentionAccessSheet: View {
    public enum Choice: Equatable { case share(SharedRole), mentionOnly, cancel }

    let who: String
    let titles: [String]
    let onChoice: (Choice) -> Void

    public init(who: String, titles: [String], onChoice: @escaping (Choice) -> Void) {
        self.who = who
        self.titles = titles
        self.onChoice = onChoice
    }

    public var body: some View {
        let theme = Theme.current
        let what = titles.count == 1 ? "“\(titles[0])”" : "\(titles.count) of your notes"
        ScrollView {
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("\(who) can't open \(what)")
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                if titles.count > 1 {
                    // Every note that would be shared and moved, by the name it has in the message.
                    ForEach(Array(titles.enumerated()), id: \.offset) { _, title in
                        Label(title, systemImage: "doc.text")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                    }
                }
                Text(titles.count == 1
                     ? "Sharing moves it into a shared doc everyone here can open; your private copy goes to Recently deleted. Or send the mention by itself."
                     : "Sharing moves each into a shared doc everyone here can open; your private copies go to Recently deleted. Or send the mentions by themselves.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            VStack(spacing: Space.s2) {
                choice("Share · Can edit", systemImage: "pencil") { onChoice(.share(.editor)) }
                choice("Share · Can view", systemImage: "eye") { onChoice(.share(.viewer)) }
                choice("Mention without sharing", systemImage: "at") { onChoice(.mentionOnly) }
            }
            HeaderPill("Cancel", expands: true) { onChoice(.cancel) }
        }
        .padding(Space.s4)
        }
        .background(Backdrop())
        .halfSheet()
    }

    private func choice(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .buttonStyle(SoftPress())
    }
}
