import SwiftUI

/// What Undo goes back to while plain text is written: one step for each pause in typing.
struct TextHistory: Equatable {
    private var steps: [String] = []
    private var last: Date?
    private let limit = 50
    var canUndo: Bool { !steps.isEmpty }

    /// Remembers `old` when a new run of typing starts, or when a lot changes at once, as in a paste.
    mutating func changed(from old: String, to new: String, at now: Date = .now) {
        let isNewRun = last.map { now.timeIntervalSince($0) > 1 } ?? true
        if isNewRun || abs(new.count - old.count) > 1 { steps.append(old) }
        if steps.count > limit { steps.removeFirst() }
        last = now
    }

    mutating func undo() -> String? {
        last = nil
        return steps.popLast()
    }
}

/// The writing bar for plain text: Mention, Link and Undo. Rich text has the Reader's bar, which adds
/// headings and lists.
public struct PlainEditorBar: View {
    @Binding private var text: String
    private let mentions: Bool
    @State private var history = TextHistory()
    @State private var undoing = false
    @State private var askingForLink = false
    @State private var link = ""

    /// `mentions` is true where typing "@" opens the picker.
    public init(text: Binding<String>, mentions: Bool) {
        _text = text
        self.mentions = mentions
    }

    /// A web address as typed, with https added when it's missing, or nil if it isn't one.
    static func address(_ typed: String) -> String? {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !words.contains(where: \.isWhitespace) else { return nil }
        let full = words.contains("://") ? words : "https://" + words
        guard let url = URL(string: full), let host = url.host(), host.contains("."), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return full
    }

    /// The text with `words` added at the end, a space before them when one is needed.
    static func adding(_ words: String, to text: String) -> String {
        text + (text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + words
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            if mentions { chip("Mention", "at") { text = Self.adding("@", to: text) } }
            chip("Link", "link") { link = ""; askingForLink = true }
            Spacer(minLength: 0)
            chip("Undo", "arrow.uturn.backward") {
                guard let earlier = history.undo() else { return }
                undoing = true
                text = earlier
            }
            .disabled(!history.canUndo)
        }
        .onChange(of: text) { old, new in
            if undoing { undoing = false } else { history.changed(from: old, to: new) }
        }
        .alert("Add a link", isPresented: $askingForLink) {
            TextField("Web address", text: $link)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            Button("Add") { if let address = Self.address(link) { text = Self.adding(address, to: text) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func chip(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        HeaderPill(title, systemImage: icon, action: action)
    }
}
