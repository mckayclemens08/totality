import SwiftUI
import TotalityUI

/// What the next touch on a page does while marking.
enum MarkTool: Equatable {
    case highlight, draw, note, text, erase
}

/// The bar under a page while marking it, as on the canvas.
struct MarkBar: View {
    @Binding var tool: MarkTool
    @Binding var color: ReaderMark.Color
    @Binding var width: Double
    let canUndo: Bool
    let onUndo: () -> Void
    /// Where words are dragged over rather than selected, so underline has no menu of its own.
    var underlines: Binding<Bool>?

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            button("Highlight", "highlighter", .highlight)
            button("Draw", "square.and.pencil", .draw)
            button("Note", "note.text", .note)
            button("Type on the page", "textformat.size", .text)
            button("Eraser", "eraser", .erase)
            HeaderButton("Undo", systemImage: "arrow.uturn.backward", action: onUndo)
                .disabled(!canUndo)
            Menu {
                Picker("Color", selection: $color) {
                    ForEach(ReaderMark.Color.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                if let underlines {
                    Picker("Words", selection: underlines) {
                        Text("Highlight").tag(false)
                        Text("Underline").tag(true)
                    }
                }
                Picker("Pen", selection: $width) {
                    Text("Thin pen").tag(InkStroke.thin)
                    Text("Thick pen").tag(InkStroke.thick)
                }
            } label: {
                Circle()
                    .fill(PDFMarks.ink(color).color)
                    .frame(width: Space.s5, height: Space.s5)
                    .frame(minWidth: Space.s6, minHeight: Space.s6)
            }
            .accessibilityLabel("Color and pen, \(color.rawValue)")
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s1)
        .neumorphic(.raised, in: Capsule())
        .foregroundStyle(theme.textPrimary.color)
    }

    private func button(_ title: String, _ image: String, _ value: MarkTool) -> some View {
        let theme = Theme.current
        return Button {
            tool = value
        } label: {
            Image(systemName: image)
                .frame(minWidth: Space.s6, minHeight: Space.s6)
                .background(tool == value ? theme.highlight.color : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(tool == value ? .isSelected : [])
    }
}

enum MarkAuthor: Hashable {
    case everyone, mine, person(String)

    var title: String {
        switch self {
        case .everyone: "Everyone"
        case .mine: "Mine"
        case .person(let name): name
        }
    }

    static func choices(_ authors: [MarkAuthor]) -> [MarkAuthor] {
        var result: [MarkAuthor] = [.everyone, .mine]
        for author in authors where !result.contains(author) { result.append(author) }
        return result
    }
}

/// A removal stays local while Undo is offered. Once a room receives a
/// removal it cannot be reversed by reposting the same mark, even by an admin.
struct PendingMarkRemoval {
    private(set) var pending: ReaderMarks.Version?

    mutating func take() -> ReaderMarks.Version? {
        defer { pending = nil }
        return pending
    }

    mutating func hide(_ version: ReaderMarks.Version) { pending = version }
    mutating func undo() { pending = nil }

    func visible(_ marks: [ReaderMarks.Version]) -> [ReaderMarks.Version] {
        marks.filter { $0.revision != pending?.revision }
    }
}

/// The marks on one file, with a tap to go to one.
struct MarksSheet: View {
    let marks: [ReaderMarks.Version]
    /// The doc or book as it reads now, to say which marks lost their words.
    var text: String?
    let onOpen: (ReaderMarks.Version) -> Void
    /// Makes the copy with marks, which is then saved from here, over this sheet.
    var copy: (() async -> MarkedCopy?)?
    var tooLarge = false
    /// Who made each mark, on a doc other people have too.
    var who: (@MainActor (ReaderMarks.Version) -> String)? = nil
    var author: (@MainActor (ReaderMarks.Version) -> MarkAuthor)? = nil
    var filters: [MarkAuthor]? = nil
    @State private var selected = MarkAuthor.everyone
    var mayRemove: @MainActor (ReaderMarks.Version) -> Bool = { _ in false }
    var onRemove: ((ReaderMarks.Version) -> Void)? = nil
    @State private var removal = PendingMarkRemoval()
    @State private var making = false
    @State private var failed = false
    private var copyTitle: String { making ? "Preparing…" : MarkedCopy.title(tooLarge: tooLarge) }
    @State private var made: MarkedCopy?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        let choices = filters ?? MarkAuthor.choices(marks.map { author?($0) ?? .mine })
        let visible = removal.visible(marks).listed.filter {
            selected == .everyone || !choices.contains(selected) || author?($0) == selected
        }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if author != nil {
                        FilterPills(choices, selection: $selected) { $0.title }
                            .onChange(of: choices) { if !choices.contains(selected) { selected = .everyone } }
                    }
                    if visible.isEmpty {
                        ReaderMessage(systemImage: "highlighter", title: "No marks yet", detail: "")
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(visible, id: \.revision) { version in
                                if onRemove != nil, mayRemove(version) {
                                    let remove = RowAction("Remove mark", systemImage: "trash", role: .destructive) { self.remove(version) }
                                    row(version)
                                        .contextMenu { Button("Remove mark", systemImage: "trash", role: .destructive) { self.remove(version) } }
                                        .swipeInCard(leading: RowAction("Open", systemImage: "arrow.up.forward") { dismiss(); onOpen(version) }, trailing: remove)
                                } else {
                                    row(version)
                                }
                                if version.revision != visible.last?.revision { Divider() }
                            }
                        }
                        .padding(.horizontal, Space.s4)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Space.s4))
                    }
                    if removal.pending != nil {
                        UndoBar("Mark removed", onUndo: { removal.undo() }, onDismiss: commitRemoval)
                    }
                    if let copy, !marks.isEmpty {
                        HeaderPill(copyTitle, expands: true, primaryText: true) {
                            making = true
                            Task {
                                made = await copy()
                                making = false
                                failed = made == nil
                            }
                        }
                        .disabled(tooLarge || making)
                        if failed && !tooLarge { Text("A copy with marks couldn’t be made.").font(Typeface.callout) }
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
                .padding(Space.s4)
                .fitsSheet()
            }
            .sheetHeader("Marks", onClose: { dismiss() })
        }
        .savesMarkedCopy($made)
        .onDisappear { commitRemoval() }
    }

    private func commitRemoval() {
        guard let version = removal.take(), mayRemove(version) else { return }
        onRemove?(version)
    }

    private func remove(_ version: ReaderMarks.Version) {
        commitRemoval()
        removal.hide(version)
    }

    private func row(_ version: ReaderMarks.Version) -> some View {
        let theme = Theme.current
        return Button {
            dismiss()
            onOpen(version)
        } label: {
            HStack(spacing: Space.s3) {
                Capsule().fill(PDFMarks.ink(version.mark.color).color).frame(width: Space.s1)
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(version.title).font(Typeface.headline).lineLimit(1)
                    Text(version.detail(replies: marks.replies(to: version.mark.id).count, text: text, who: who?(version)))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Asks where to save a copy with marks, once one has been made.
    func savesMarkedCopy(_ copy: Binding<MarkedCopy?>) -> some View {
        fileExporter(
            isPresented: Binding(get: { copy.wrappedValue != nil }, set: { if !$0 { copy.wrappedValue = nil } }),
            document: copy.wrappedValue, contentType: .pdf, defaultFilename: copy.wrappedValue?.name
        ) { _ in copy.wrappedValue = nil }
    }
}

/// A note being written: a new one on some words, a reply to one, or words to put on a page.
struct NoteDraft: Identifiable {
    let id = UUID()
    /// The words it's about.
    var quote = ""
    var color = ReaderMark.Color.yellow
    /// The comment already there, which makes this a reply.
    var thread: ReaderMarks.Version?
    var title = "Note"
    /// Words already in the field.
    var typed = ""
    /// Makes the mark from what was typed.
    var make: (String) -> ReaderMark
}

extension ReaderMark {
    /// A mark on words in reading text, held to the words themselves.
    static func held(_ kind: Kind, over range: NSRange, in text: String) -> ReaderMark? {
        guard let anchor = TextAnchor(range, in: text) else { return nil }
        return ReaderMark(kind: kind, color: .yellow, spots: [], passage: anchor.quote, anchor: anchor)
    }
}

extension NoteDraft {
    /// A first note on words.
    static func note(on base: ReaderMark) -> NoteDraft {
        NoteDraft(quote: base.passage, color: base.color) { words in
            var made = base
            made.body = words
            return made
        }
    }

    /// Opens an existing comment to read it and answer.
    static func reply(to thread: ReaderMarks.Version) -> NoteDraft {
        NoteDraft(quote: thread.mark.passage, color: thread.mark.color, thread: thread) { words in
            ReaderMark(
                kind: .comment, color: thread.mark.color, spots: thread.mark.spots, passage: thread.mark.passage,
                body: words, parent: thread.mark.id, anchor: thread.mark.anchor
            )
        }
    }
}

struct NoteSheet: View {
    let draft: NoteDraft
    var replies: [ReaderMarks.Version] = []
    let onSave: (ReaderMark) -> Void
    var onDelete: ((ReaderMarks.Version) -> Void)?
    var who: (@MainActor (ReaderMarks.Version) -> String)? = nil
    var mayDelete: @MainActor (ReaderMarks.Version) -> Bool = { _ in true }

    @State private var words = ""
    @Environment(\.dismiss) private var dismiss

    private var typed: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if !draft.quote.isEmpty {
                        HStack(spacing: Space.s3) {
                            Capsule().fill(PDFMarks.ink(draft.color).color).frame(width: Space.s1)
                            Text(draft.quote.readerQuote)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let thread = draft.thread {
                        ForEach([thread] + replies, id: \.revision) { version in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: Space.hairline) {
                                    if let who {
                                        Text(who(version)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                    }
                                    Text(version.mark.body ?? "")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityElement(children: .combine)
                                if let onDelete, mayDelete(version) {
                                    Button("Delete note", systemImage: "trash") {
                                        onDelete(version)
                                        if version.revision == thread.revision { dismiss() }
                                    }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    TextField(draft.thread == nil ? draft.title : "Reply", text: $words, axis: .vertical)
                        .lineLimit(3...)
                        .raisedField()
                    HeaderPill("Save", isProminent: true, expands: true) {
                        onSave(draft.make(typed))
                        dismiss()
                    }
                    .disabled(typed.isEmpty)
                }
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(Space.s4)
            }
            .sheetHeader(draft.title, onClose: { dismiss() })
        }
        .onAppear { if words.isEmpty { words = draft.typed } }
        .presentationDetents([.medium, .large])
    }
}
