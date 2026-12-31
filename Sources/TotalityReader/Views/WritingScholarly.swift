import SwiftUI
import UniformTypeIdentifiers
import TotalityCore
import TotalityUI

/// Picks a reference to cite. The list comes from every reference library in the Reader.
struct CitationPicker: View {
    let references: [References.Summary]
    var style: Binding<WritingStyle>? = nil
    /// Takes in a .bib or CSL JSON file, which is where sources come from.
    var onNewSource: (([URL]) -> Void)? = nil
    @State private var choosingSource = false
    let onPick: (References.Summary) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var shown: [References.Summary] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return references }
        return references.filter { reference in
            terms.allSatisfy { term in
                [reference.author, reference.year, reference.title, reference.id].contains { SearchText.find(term, in: $0) != nil }
            }
        }
    }

    var body: some View {
        let theme = Theme.current
        let shown = self.shown
        NavigationStack {
            VStack(spacing: 0) {
                if let style {
                    HStack(spacing: Space.s2) {
                        ForEach(WritingStyle.allCases) { choice in
                            FilterPill(choice.name, isSelected: style.wrappedValue == choice) { style.wrappedValue = choice }
                        }
                        Spacer()
                    }
                    .padding([.horizontal, .top], Space.s4)
                }
                if references.isEmpty {
                    ReaderMessage(
                        systemImage: "books.vertical",
                        title: "No .bib or CSL JSON files in the Reader yet"
                    )
                    newSource.padding(Space.s4)
                } else {
                    SearchBox("Author, year or title", text: $query)
                        .padding([.horizontal, .top], Space.s4)
                    if shown.isEmpty {
                        ReaderMessage(systemImage: "magnifyingglass", title: "No matches")
                    } else {
                        List(shown) { reference in
                            Button {
                                onPick(reference)
                                dismiss()
                            } label: {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "book")
                                        .foregroundStyle(theme.textPrimary.color)
                                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                                        .background(theme.chip.color, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(Self.heading(reference))
                                            .font(Typeface.headline)
                                            .foregroundStyle(theme.textPrimary.color)
                                            .lineLimit(2)
                                        Text(reference.title.isEmpty ? "@" + reference.id : reference.title)
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .glassGroupRow(GlassGroupPosition(reference, in: shown))
                        }
                        .contentMargins(.top, Space.s4, for: .scrollContent)
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                    newSource.padding(Space.s4)
                }
            }
            .background(Backdrop())
            .sheetHeader("Citation", onClose: { dismiss() })
            .fileImporter(
                isPresented: $choosingSource,
                allowedContentTypes: [.json, UTType(filenameExtension: "bib") ?? .plainText],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result { onNewSource?(urls) }
            }
        }
    }

    @ViewBuilder private var newSource: some View {
        if onNewSource != nil {
            HeaderPill("New source", systemImage: "plus", expands: true) { choosingSource = true }
        }
    }
}

extension CitationPicker {
    /// "Shepherd, N. (1977)", or whatever of that the entry has.
    static func heading(_ reference: References.Summary) -> String {
        let author = reference.author.isEmpty ? "@" + reference.id : reference.author
        return reference.year.isEmpty ? author : "\(author) (\(reference.year))"
    }
}

/// Picks a section, figure or table to refer to. A heading without a label gets one when it's picked.
struct CrossReferencePicker: View {
    let labels: [WritingLabel]
    let headings: [WritingHeading]
    let onPick: (String) -> Void
    let onLabel: (WritingHeading) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let labelled = Set(labels.filter { $0.kind == "sec" }.map(\.caption))
        let unlabelled = headings.filter { !labelled.contains($0.text) }
        NavigationStack {
            Group {
                if labels.isEmpty && unlabelled.isEmpty {
                    ReaderMessage(
                        systemImage: "arrow.turn.down.right",
                        title: "Nothing to refer to yet"
                    )
                } else {
                    List {
                        if !labels.isEmpty {
                            ListHeading("Labelled")
                            ForEach(labels) { label in
                                row(label.title, detail: "@" + label.id) {
                                    onPick(label.id)
                                }
                                .glassGroupRow(GlassGroupPosition(label, in: labels))
                            }
                        }
                        if !unlabelled.isEmpty {
                            ListHeading("Headings")
                            ForEach(unlabelled) { heading in
                                row(heading.text, detail: "Heading \(heading.level)") {
                                    onLabel(heading)
                                }
                                .glassGroupRow(GlassGroupPosition(heading, in: unlabelled))
                            }
                            // Picking one changes the doc, so it's said here.
                            ListNote("Picking one gives it a label, such as {#sec:method}, at the end of its line.")
                        }
                    }
                    .contentMargins(.top, 0, for: .scrollContent)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Backdrop())
            .sheetHeader("Refer to", close: "Cancel", onClose: { dismiss() })
        }
    }

    private func row(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button {
            action()
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color).lineLimit(2)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
    }
}
