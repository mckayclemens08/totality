import CoreTransferable
import SwiftUI
import TotalityUI
import UniformTypeIdentifiers

struct BookFind: View {
    let text: String
    let open: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Hit] = []

    @State private var limit = 100
    struct Hit: Identifiable, Sendable {
        let id: Int
        let excerpt: String
    }

    nonisolated static func hits(in text: String, for query: String, limit: Int = 100) -> [Hit] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let source = text as NSString
        var start = 0
        var hits: [Hit] = []
        while start < source.length, hits.count < limit, !Task.isCancelled {
            let range = source.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: NSRange(location: start, length: source.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            let left = max(0, range.location - 36)
            let right = min(source.length, NSMaxRange(range) + 64)
            hits.append(Hit(id: range.location, excerpt: source.substring(with: NSRange(location: left, length: right - left))))
            start = NSMaxRange(range)
        }
        return hits
    }

    var body: some View {
        VStack {
            SearchBox("Find in book", text: $query)
            PageScroll {
                LazyVStack(spacing: Space.s3) {
                    if !query.isEmpty, results.isEmpty { Text("No matches") }
                    ForEach(results.prefix(limit)) { hit in
                        Button { dismiss(); open(hit.id) } label: {
                            Text(hit.excerpt).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                    if results.count > limit { HeaderPill("More matches") { limit += 100 } }
                }
            }
        }
        .padding(Space.s4)
        .font(Typeface.body)
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheetHeader("Find", onClose: { dismiss() })
        .onChange(of: query) { limit = 100 }
        .task(id: "\(limit)-\(query)") {
            let task = Task.detached { [text, query, limit] in Self.hits(in: text, for: query, limit: limit + 1) }
            let found = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { results = found }
        }
    }
}

private struct BookTransfer: Transferable {
    let data: Data
    let filename: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .data) { (book: BookTransfer) in book.data }
            .suggestedFileName { $0.filename }
    }
}

struct BookExport: View {
    let item: ReaderItem
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var book: BookTransfer?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let book {
                ShareLink(item: book, preview: SharePreview(book.filename)) {
                    Label("Send or save", systemImage: "square.and.arrow.up")
                }
            } else if failed {
                ReaderMessage(systemImage: "doc", title: "This book couldn’t be opened", retry: { attempt += 1 })
            } else { ProgressView() }
        }
        .sheetHeader("Send or save", onClose: { dismiss() })
        .halfSheet()
        .task(id: attempt) {
            failed = false
            do {
                let data = try await model.fileData(of: item.id)
                let suffix = item.mime == ReadableText.epubMime ? "epub" : "html"
                book = BookTransfer(data: data, filename: (item.displayTitle as NSString).deletingPathExtension + "." + suffix)
            } catch { failed = true }
        }
    }
}
