import SwiftUI
import TotalityCore
import TotalityUI

/// A writing page without a Reader note, autosave, library or sync.
public struct ReaderDocumentEditor: DocumentEditing {
    public init() {}

    @MainActor public func editor(markdown: String, save: @escaping @MainActor (String) async -> Void) -> AnyView {
        AnyView(EmbeddedWritingPage(markdown: markdown, save: save))
    }
}

private struct EmbeddedWritingPage: View {
    let markdown: String
    let save: @MainActor (String) async -> Void
    @State private var editor = WritingEditorController()
    @State private var saving = false
    @State private var failedRead = false

    var body: some View {
        VStack(spacing: Space.s2) {
            WritingEditorView(controller: editor, webView: editor.webView)
                .overlay {
                    switch editor.phase {
                    case .starting: ProgressView()
                    case .ready: EmptyView()
                    case .failed:
                        EmptyCard("Editor couldn't load", systemImage: "exclamationmark.circle") {
                            HeaderPill("Try again") { Task { await editor.retry() } }
                        }
                    }
                }
            if editor.mention.active, MentionText.typing("@" + editor.mention.query) != nil {
                MentionPicker(query: editor.mention.query) { editor.insertMention($0) }
            }
            if failedRead { StateBanner("Couldn't read the latest changes.", systemImage: "exclamationmark.circle") }
            HeaderPill("Save", isProminent: true) {
                saving = true
                Task {
                    defer { saving = false }
                    guard let text = await editor.currentMarkdown(), editor.phase == .ready else {
                        failedRead = true
                        return
                    }
                    failedRead = false
                    await save(text)
                }
            }
            .disabled(saving || editor.phase != .ready)
        }
        .task {
            guard editor.webView == nil else { return }
            editor.load(markdown, placeholder: "")
            await editor.start()
        }
    }
}
