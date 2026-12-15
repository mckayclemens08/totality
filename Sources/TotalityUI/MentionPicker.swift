import SwiftUI
import TotalityCore

/// One of your own things that can be mentioned: a doc, a list, an event.
public struct MentionItem: Hashable, Sendable, Identifiable {
    public let mention: Mention
    /// The quiet line under the title, such as the module or the group it's in.
    public let detail: String
    public var id: String { mention.token }

    public init(mention: Mention, detail: String) {
        self.mention = mention
        self.detail = detail
    }
}

/// Who and what the `@` picker offers. The app sets it from the `ModuleRegistry`; modules only read it,
/// so none of them imports another to find a person or a doc.
public struct MentionSuggestions: Sendable {
    public var people: @Sendable (String) async -> [ProfileSuggestion]
    public var items: @Sendable (String) async -> [MentionItem]

    public init(people: @escaping @Sendable (String) async -> [ProfileSuggestion],
                items: @escaping @Sendable (String) async -> [MentionItem] = { _ in [] }) {
        self.people = people
        self.items = items
    }
}

extension EnvironmentValues {
    /// Set once, near the top of the app. Without it the picker offers dates only.
    @Entry public var mentionSuggestions: MentionSuggestions? = nil
    /// What tapping a mention does. Without it, mentions are drawn but don't open anything.
    @Entry public var openMention: (@MainActor (Mention) -> Void)? = nil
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
    var now: () -> Date = Date.init

    @Environment(\.mentionSuggestions) private var source
    @State private var people: [ProfileSuggestion] = []
    @State private var items: [MentionItem] = []
    @State private var looked = false

    public init(query: String, onPick: @escaping (Mention) -> Void) {
        self.query = query
        self.onPick = onPick
    }

    private var dates: [Mention] { MentionText.dates(for: query, now: now()) }

    public var body: some View {
        let theme = Theme.current
        let nothing = looked && people.isEmpty && items.isEmpty && dates.isEmpty
        ScrollView {
        VStack(alignment: .leading, spacing: Space.s2) {
            if nothing {
                Text(query.isEmpty ? "Type a name, a doc or a day." : "No one matches “@\(query)”. It stays as text.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s1)
            }
            if !people.isEmpty {
                section("People")
                ForEach(people.prefix(4)) { person in
                    row(title: person.displayName ?? "@\(person.handle)", detail: "@\(person.handle)", symbol: nil, initial: person.displayName ?? person.handle) {
                        onPick(.person(handle: person.handle))
                    }
                }
            }
            if !items.isEmpty {
                section("Docs")
                ForEach(items.prefix(3)) { item in
                    row(title: item.mention.shown, detail: item.detail, symbol: "doc.text", initial: nil) { onPick(item.mention) }
                }
            }
            if !dates.isEmpty {
                section("Dates")
                ForEach(dates, id: \.self) { date in
                    row(title: date.shown, detail: "A reminder for you", symbol: "calendar", initial: nil) { onPick(date) }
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
        try? await Task.sleep(for: Motion.typingPause)
        guard !Task.isCancelled else { return }
        let typed = query
        async let foundPeople = typed.isEmpty ? [] : (source?.people(typed) ?? [])
        async let foundItems = typed.count < 2 ? [] : (source?.items(typed) ?? [])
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

    private func row(title: String, detail: String, symbol: String?, initial: String?, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                Group {
                    if let symbol {
                        Image(systemName: symbol).font(Typeface.callout)
                    } else {
                        Text(initial.flatMap(\.first).map { String($0).uppercased() } ?? "?").font(Typeface.callout)
                    }
                }
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: Space.s6, height: Space.s6)
                .neumorphic(.raised, in: Circle())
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
