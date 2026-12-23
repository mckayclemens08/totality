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
            ModuleHeader("Quick switcher", backTitle: "Close", onBack: { dismiss() })
                .keyboardShortcut(.cancelAction)
            .padding(.bottom, Space.s1)
            HStack(spacing: Space.s2) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                TextField("Find a title or folder", text: $query, prompt: .prompt("Find a title or folder"))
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
                            .touchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(Typeface.body)
            .raisedField()
            PageScroll {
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
                .padding(.vertical, Space.s2)
            }
            .topScrollFade()
            HeaderPill("Search inside text", systemImage: "text.magnifyingglass") {
                onSearch(query.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .headerPageInsets()
        .frame(minWidth: Space.s8 * 4, idealWidth: Space.s8 * 7, idealHeight: Space.s8 * 8)
        .background(Backdrop())
        .task { focused = true }
    }
}
