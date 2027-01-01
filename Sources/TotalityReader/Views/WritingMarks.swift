import SwiftUI
import TotalityCore
import TotalityUI

/// Where one of the person's marks is in a doc now, for the page to paint.
struct WritingMarkSpan: Equatable, Sendable {
    let id: UUID
    /// In UTF-16 units of the doc's Markdown, which is what the page counts in.
    let from, to: Int
    let color: ReaderMark.Color
    let isComment: Bool

    /// The marks held to words that are still in `text`. One whose words are gone is painted nowhere, and
    /// stays in the Marks list, which says so.
    static func placed(_ marks: [ReaderMarks.Version], in text: String) -> [WritingMarkSpan] {
        marks.compactMap { version in
            guard version.mark.parent == nil, let range = version.mark.anchor?.locate(in: text) else { return nil }
            return WritingMarkSpan(
                id: version.mark.id, from: range.location, to: NSMaxRange(range), color: version.mark.color,
                isComment: version.mark.kind == .comment
            )
        }
    }

    @MainActor var argument: [String: Any] {
        ["id": id.uuidString, "from": from, "to": to, "comment": isComment, "color": WritingPage.css(PDFMarks.ink(color))]
    }
}

/// Highlights and comments on the writing page: painting them, what choosing words offers, and the list.
/// They're sealed beside the doc, as marks on a book are, and never written into its words.
struct WritingMarking: ViewModifier {
    let source: MarkSource
    let editor: WritingEditorController
    var ask: ((String) -> Void)?
    @Binding var showsMarks: Bool

    init(item: ReaderItem, model: ReaderModel, editor: WritingEditorController, ask: ((String) -> Void)? = nil, showsMarks: Binding<Bool>) {
        self.init(source: .own(item, model), editor: editor, ask: ask, showsMarks: showsMarks)
    }

    init(source: MarkSource, editor: WritingEditorController, ask: ((String) -> Void)? = nil, showsMarks: Binding<Bool>) {
        self.source = source
        self.editor = editor
        self.ask = ask
        _showsMarks = showsMarks
    }

    @State private var session: MarkingSession?
    @State private var opened: ReaderMarks.Version?

    func body(content: Content) -> some View {
        content
            .task(id: source.key) {
                let source = source
                let made = MarkingSession { await source.change($0) }
                made.marks = await source.load()
                session = made
                offer()
                paint()
            }
            .onChange(of: source.arrived) {
                let load = source.load
                Task { session?.marks = await load() }
            }
            .onChange(of: editor.revision) { paint() }
            .onChange(of: editor.phase) { paint() }
            .onChange(of: session?.marks) { paint() }
            .sheet(isPresented: $showsMarks, onDismiss: show) {
                MarksSheet(
                    marks: session?.marks ?? [], text: editor.text, onOpen: { opened = $0 }, who: source.who,
                    mayRemove: source.mayRemove, onRemove: { version in Task { await session?.erase([version.revision]) } },
                    onUndo: { Task { await session?.undo() } })
            }
            .sheet(item: Binding(get: { session?.draft }, set: { session?.draft = $0 })) { draft in
                if let session {
                    NoteSheet(
                        draft: draft, replies: draft.thread.map { session.marks.replies(to: $0.mark.id) } ?? [],
                        onSave: { mark in Task { await session.add(mark) } },
                        onDelete: { version in Task { await session.erase([version.revision]) } },
                        who: source.who, mayDelete: source.mayRemove)
                }
            }
    }

    private func paint() {
        editor.showMarks(WritingMarkSpan.placed(session?.marks ?? [], in: editor.text))
    }

    /// Goes to a mark picked from the list, once the list is gone.
    private func show() {
        guard let version = opened else { return }
        opened = nil
        if let range = version.mark.anchor?.locate(in: editor.text) { editor.run("jump", range.location) }
        if version.mark.kind == .comment { session?.draft = .reply(to: version) }
    }

    private func offer() {
        editor.onMark = { id in
            if let thread = session?.marks.first(where: { $0.mark.id == id }) { session?.draft = .reply(to: thread) }
        }
        var actions: [BookAction] = [.highlight, .note]
        if source.addToTasks != nil { actions.append(.addToTasks) }
        if ask != nil { actions.append(.ask) }
        editor.offer(actions) { action in Task { await chose(action) } }
    }

    private func chose(_ action: BookAction) async {
        guard let chosen = await editor.selection(), !chosen.text.isEmpty else {
            source.cannot()
            return
        }
        switch action {
        case .addToTasks: source.addToTasks?(chosen.text)
        case .ask: ask?(chosen.text)
        case .highlight, .note:
            let range = NSRange(location: chosen.from, length: chosen.to - chosen.from)
            guard let base = ReaderMark.held(action == .note ? .comment : .highlight, over: range, in: editor.text) else {
                source.cannot()
                return
            }
            if action == .note { session?.draft = .note(on: base) } else { await session?.add(base) }
        }
    }
}
