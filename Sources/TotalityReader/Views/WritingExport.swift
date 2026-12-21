import SwiftUI
import TotalityUI
import UniformTypeIdentifiers

/// The kinds of file a doc exports to.
enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf, word, markdown

    var id: String { rawValue }
    var name: String {
        switch self {
        case .pdf: "PDF"
        case .word: "Word (.docx)"
        case .markdown: "Markdown (.md)"
        }
    }
    var contentType: UTType {
        switch self {
        case .pdf: .pdf
        case .word: ExportFile.docx
        case .markdown: ExportFile.markdown
        }
    }
    var fileExtension: String {
        switch self {
        case .pdf: "pdf"
        case .word: "docx"
        case .markdown: "md"
        }
    }
}

/// Encodes plain Markdown text as UTF-8 bytes for `.md` export.
enum MarkdownExporter {
    static func data(from markdown: String) -> Data {
        Data(markdown.utf8)
    }
}

/// A finished export, handed to the system's save sheet. It's an ordinary file from here on.
struct ExportFile: FileDocument {
    static let docx = UTType(filenameExtension: "docx") ?? .data
    static let markdown = UTType(filenameExtension: "md") ?? .plainText
    static var readableContentTypes: [UTType] { [.pdf, docx, markdown] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Chooses how a doc exports, makes the file, and hands it to the save sheet.
struct ExportSheet: View {
    let item: ReaderItem
    let model: ReaderModel
    /// Reads Markdown for export through the writing page, which knows the citations and notes.
    let read: (String) async -> ExportDocument?
    /// The open doc's words, saved first.
    let currentText: () async -> String
    /// For the journal (issue 128): the days with writing, so a range of them can go out instead of all.
    var journalDays: [String] = []

    private enum Phase: Equatable {
        case choosing, working, failed(String)
    }

    @AppStorage("reader.export.format") private var format = ExportFormat.pdf
    @AppStorage("reader.export.template") private var template = ExportTemplate.doc
    @AppStorage("reader.export.paper") private var paper = PaperSize.local
    @AppStorage("reader.writing.serif") private var serif = false
    @State private var chapters = false
    @State private var someDays = false
    @State private var firstDay = Date()
    @State private var lastDay = Date()
    @State private var phase = Phase.choosing
    @State private var file: ExportFile?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private var siblings: [ReaderItem] {
        guard let folder = item.folderID else { return [] }
        return model.items
            .filter { $0.kind == .note && $0.folderID == folder }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s2) {
                ModuleHeader("Export", onBack: nil) {
                    if case .working = phase {
                        ProgressView().accessibilityLabel("Making the file")
                    } else {
                        HeaderPill("Export", isProminent: true) { Task { await export() } }
                    }
                }
                .overlay(alignment: .leading) {
                    HeaderButton("Cancel", systemImage: "xmark") { dismiss() }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    Picker("Format", selection: $format) {
                                        ForEach(ExportFormat.allCases) { Text($0.name).tag($0) }
                                    }
                                    if format != .markdown {
                                        Picker("Layout", selection: $template) {
                                            ForEach(ExportTemplate.allCases) { Text($0.name).tag($0) }
                                        }
                                        Picker("Paper", selection: $paper) {
                                            ForEach(PaperSize.allCases) { Text($0.name).tag($0) }
                                        }
                                    }
                                }
                                .padding(.vertical, Space.s2)
                            }
                            Text(format == .markdown ? "Exports the doc's raw Markdown text as a .md file." : template.detail)
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                        if let first = journalDays.first.flatMap(Self.date), let last = journalDays.last.flatMap(Self.date) {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                GlassGroup {
                                    VStack(alignment: .leading, spacing: Space.s3) {
                                        Toggle("Only some days", isOn: $someDays)
                                        if someDays {
                                            DateTimeField("From", selection: $firstDay, in: first...max(first, last), displayedComponents: .date)
                                            DateTimeField("To", selection: $lastDay, in: first...max(first, last), displayedComponents: .date)
                                        }
                                    }
                                    .padding(.vertical, Space.s2)
                                }
                                Text("Each day goes in under its date, with the notes added to it.")
                                    .font(Typeface.caption)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            }
                            .onAppear {
                                firstDay = first
                                lastDay = last
                            }
                        }
                        if siblings.count > 1 {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                GlassGroup {
                                    Toggle("Every doc in this folder", isOn: $chapters)
                                }
                                Text("The \(siblings.count) docs in this folder go in as chapters, in title order, each on a new page. Number their titles, like 01 Opening, to set the order.")
                                    .font(Typeface.caption)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            }
                        }
                        switch phase {
                        case .working:
                            GlassGroup {
                                Text("Making the file").foregroundStyle(theme.textSecondary.color)
                            }
                        case .failed(let reason):
                            GlassGroup {
                                Text(reason).foregroundStyle(theme.textPrimary.color)
                            }
                        case .choosing:
                            EmptyView()
                        }
                        Text(
                            format == .markdown
                            ? "The exported file isn't sealed. It's a plain Markdown file that any text editor can open."
                            : "The exported file isn't sealed. It's an ordinary file, and anyone you give it to can read it. Citations, footnotes, images from your Reader and the bibliography go in. Images on the internet are left as their captions."
                        )
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    }
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .pickerStyle(.menu)
                    .padding(Space.s4)
                }
            }
            .background(Backdrop())
            .tint(Theme.current.accent.color)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .fileExporter(
                isPresented: $saving, document: file, contentType: format.contentType,
                defaultFilename: "\(Self.filename(journalDays.isEmpty ? item.displayTitle : "Journal")).\(format.fileExtension)"
            ) { result in
                if case .failure = result { phase = .failed("The file wasn't saved. Try again.") } else { dismiss() }
            }
        }
    }

    private func export() async {
        phase = .working
        let chapterDocs = chapters ? siblings : []
        let text = if !journalDays.isEmpty, someDays {
            await model.journalManuscript(from: Self.day(min(firstDay, lastDay)), to: Self.day(max(firstDay, lastDay)))
        } else if chapters {
            await chapterText(chapterDocs)
        } else {
            await currentText()
        }
        let data: Data?
        if format == .markdown {
            data = MarkdownExporter.data(from: text)
        } else {
            guard let document = await read(text) else {
                phase = .failed("The doc couldn't be read for export.")
                return
            }
            let noteIDs = chapters ? chapterDocs.map(\.id) : [item.id]
            let images = await model.exportImages(for: document, near: item.folderID, noteIDs: noteIDs)
            data = switch format {
            case .word: WordExporter.docx(document, template: template, paper: paper, images: images)
            case .pdf: PDFExporter.pdf(document, template: template, paper: paper, images: images, serif: serif)
            case .markdown: MarkdownExporter.data(from: text)
            }
        }
        guard let data else {
            phase = .failed(Self.failureMessage(for: format))
            return
        }
        file = ExportFile(data: data)
        phase = .choosing
        saving = true
    }

    static func failureMessage(for format: ExportFormat) -> String {
        switch format {
        case .pdf: "The PDF couldn't be made. Try again."
        case .word: "The Word file couldn't be made. Try again."
        case .markdown: "The Markdown file couldn't be made. Try again."
        }
    }

    private func chapterText(_ docs: [ReaderItem]) async -> String {
        var texts: [String] = []
        for doc in docs {
            texts.append(doc.id == item.id ? await currentText() : await model.markdownForExport(doc.id) ?? "")
        }
        return ExportDocument.manuscript(texts)
    }

    /// A journal day as the date picker shows it, at noon so no clock change moves it.
    private static func date(_ day: String) -> Date? {
        JournalClock.noon(of: day, zone: .current)
    }

    /// The journal day a picked date names, by its calendar date alone.
    private static func day(_ date: Date) -> String {
        JournalClock.key(JournalClock.calendar(.current).dateComponents([.year, .month, .day], from: date))
    }

    /// A filename without the characters file systems refuse.
    nonisolated static func filename(_ title: String) -> String {
        let cleaned = title.unicodeScalars.map { "/\\:*?\"<>|".unicodeScalars.contains($0) || $0.value < 0x20 ? "-" : String($0) }.joined()
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(120))
    }
}
