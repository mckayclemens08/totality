import SwiftUI
import TotalityUI

struct QuickSwitcherView: View {
    let library: ReaderLibrary
    let onOpen: (ReaderItem) -> Void
    let onSearch: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""

    var body: some View {
        let theme = Theme.current
        let matches = library.quickMatches(query)
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Quick Switcher").font(Typeface.title)
                Spacer()
                HeaderPill("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: Space.s2) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                TextField("Find a title or folder", text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit {
                        if let first = matches.first { onOpen(first) }
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(Typeface.body)
            .raisedField()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.s2) {
                    if matches.isEmpty {
                        Text(query.isEmpty ? "Your library is empty." : "No matching titles.")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ForEach(matches) { item in
                        Button { onOpen(item) } label: {
                            ReaderRow(item: item, snippet: library.location(of: item))
                                .itemCard()
                        }
                        .buttonStyle(SoftPress())
                    }
                }
                .padding(Space.s2)
            }
            HeaderPill("Search inside text", systemImage: "text.magnifyingglass") {
                onSearch(query.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(Space.s4)
        .frame(minWidth: Space.s8 * 4, idealWidth: Space.s8 * 7, idealHeight: Space.s8 * 8)
        .background(theme.bg.color)
        .task { focused = true }
    }
}
