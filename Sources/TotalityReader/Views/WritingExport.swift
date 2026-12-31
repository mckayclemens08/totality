import SwiftUI
import TotalityUI
import UniformTypeIdentifiers

/// The kinds of file a doc exports to.
enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf, word, markdown

    var id: String { rawValue }
    var shortName: String {
        switch self {
        case .pdf: "PDF"
        case .word: "Word"
        case .markdown: "Markdown"
        }
    }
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

/// The kinds of file a doc is saved as that the system has no name for.
enum ExportFile {
    static let docx = UTType(filenameExtension: "docx") ?? .data
    static let markdown = UTType(filenameExtension: "md") ?? .plainText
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
    /// The journal between two days, today's page included as it's typed.
    var journalText: (_ first: String, _ last: String) async -> String = { _, _ in "" }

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
    @State private var file: SavedFile?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private var isJournal: Bool { item.kind == .journal || item.journal != nil }
    @State private var confirmsCopy = false
    @State private var journalFormat = ExportFormat.pdf
    private var selectedFormat: ExportFormat { isJournal ? journalFormat : format }

    private var siblings: [ReaderItem] {
        guard !isJournal, let folder = item.folderID else { return [] }
        return model.items
            .filter { $0.kind == .note && $0.folderID == folder }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HStack(spacing: Space.s2) {
                        ForEach(ExportFormat.allCases) { choice in
                            FilterPill(choice.shortName, isSelected: selectedFormat == choice) {
                                if isJournal { journalFormat = choice } else { format = choice }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if !isJournal, format != .markdown {
                        GlassGroup {
                            VStack(spacing: 0) {
                                ForEach(ExportTemplate.allCases) { choice in
                                    if choice != ExportTemplate.allCases.first { RowLine() }
                                    templateRow(choice)
                                }
                            }
                        }
                        GlassGroup {
                            PickerRow("Paper", selection: $paper) {
                                ForEach(PaperSize.allCases) { Text($0.name).tag($0) }
                            }
                            .padding(.vertical, Space.s2)
                        }
                    }
                        if let first = journalDays.first.flatMap(Self.date), let last = journalDays.last.flatMap(Self.date) {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                GlassGroup {
                                    VStack(alignment: .leading, spacing: Space.s3) {
                                        PickerRow("Days", selection: $someDays) {
                                            Text("All days").tag(false)
                                            Text("Date range").tag(true)
                                        }
                                        if someDays {
                                            DateTimeField("From", selection: $firstDay, in: first...max(first, last), displayedComponents: .date)
                                            DateTimeField("To", selection: $lastDay, in: first...max(first, last), displayedComponents: .date)
                                        }
                                    }
                                    .padding(.vertical, Space.s2)
                                }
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
                                Text("\(siblings.count) docs, as chapters in title order.")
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
                        if isJournal {
                            ExportWarning("copy of your journal", extra: "Anyone with the file can read it.")
                        } else {
                            ExportWarning("\(format == .word ? "Word" : format == .pdf ? "PDF" : "Markdown") file", extra: format == .markdown ? nil : "Images on the internet are left as their captions.")
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .pickerStyle(.menu)
                    .padding(Space.s4)
                }
                .topScrollFade()
                .safeAreaInset(edge: .bottom) {
                    Group {
                        if case .working = phase {
                            ProgressView().accessibilityLabel("Making the file")
                        } else {
                            HeaderPill("Export", isProminent: true, expands: true) {
                                if isJournal { confirmsCopy = true }
                                else { Task { await export() } }
                            }
                        }
                    }
                    .padding(Space.s4)
                }
            .background(Backdrop())
            .sheetHeader("Export", onClose: { dismiss() })
            .tint(Theme.current.accent.color)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .alert("Make a readable copy?", isPresented: $confirmsCopy) {
                Button("Continue") { Task { await export(confirmed: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The exported journal is unencrypted. Anyone with the file can read it.")
            }
            .savesFile(
                isPresented: $saving, file,
                named: "\(Self.filename(isJournal ? "Journal" : item.displayTitle)).\(selectedFormat.fileExtension)",
                type: selectedFormat.contentType, onDone: { file = nil }, onSaved: { dismiss() }
            )
        }
    }

    private func templateRow(_ choice: ExportTemplate) -> some View {
        Button { template = choice } label: {
            HStack {
                Text(choice.name)
                Spacer()
                Image(systemName: template == choice ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Metric.headerButton)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(template == choice ? .isSelected : [])
    }

    private func export(confirmed: Bool = false) async {
        guard phase != .working else { return }
        phase = .working
        file = nil
        let format = selectedFormat
        let template = isJournal ? ExportTemplate.doc : self.template
        let chapterDocs = chapters ? siblings : []
        let text: String
        if isJournal {
            guard let allowed = await JournalExport.manuscript(confirmed: confirmed, authenticate: JournalExport.authenticate, read: {
                if someDays {
                    return await journalText(Self.day(min(firstDay, lastDay)), Self.day(max(firstDay, lastDay)))
                }
                return await currentText()
            }) else {
                phase = .failed("The export wasn’t confirmed. No file was made.")
                return
            }
            guard !allowed.isEmpty else {
                phase = .failed("There’s no writing in those days.")
                return
            }
            text = allowed
        } else if chapters {
            text = await chapterText(chapterDocs)
        } else {
            text = await currentText()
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
            let images = isJournal ? [:] : await model.exportImages(for: document, near: item.folderID, noteIDs: noteIDs)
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
        file = SavedFile(data)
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
