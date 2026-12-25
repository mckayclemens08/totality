import SwiftUI

/// What can be done with a file someone sent you, the same in Mail and Messages: read it here, or save it out.
public struct ReceivedFileMenu<Label: View>: View {
    private let name: String
    private let opensOnTap: Bool
    private let read: (@MainActor () async -> Void)?
    private let contents: @MainActor () async -> Data?
    private let label: (_ isBusy: Bool) -> Label
    @State private var file: SavedFile?
    @State private var saving = false
    @State private var isBusy = false

    /// `read` keeps the file in the Reader and opens it, and is nil while the Reader can't take one.
    /// `opensOnTap` is for a file that's a button of its own: a tap does the first thing on offer.
    public init(
        _ name: String, opensOnTap: Bool = false, read: (@MainActor () async -> Void)?,
        contents: @escaping @MainActor () async -> Data?, @ViewBuilder label: @escaping (_ isBusy: Bool) -> Label
    ) {
        self.name = name
        self.opensOnTap = opensOnTap
        self.read = read
        self.contents = contents
        self.label = label
    }

    public var body: some View {
        Group {
            if opensOnTap {
                if read == nil { Button(action: save) { label(isBusy) } }
                else if ReadableFile.opens(name) {
                    Menu { choices } label: { label(isBusy) } primaryAction: { open() }
                        .accessibilityHint("Opens in the Reader")
                } else { Menu { choices } label: { label(isBusy) } primaryAction: { save() } }
            } else {
                Menu { choices } label: { label(isBusy) }
            }
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .disabled(isBusy)
        .savesFile(isPresented: $saving, file, named: name, onDone: { file = nil })
    }

    @ViewBuilder private var choices: some View {
        if read != nil { Button(ReadableFile.opens(name) ? "Open in Reader" : "Save to Reader", systemImage: "book", action: open) }
        Button("Save to Files", systemImage: "folder", action: save)
    }

    private func open() {
        guard let read else { return }
        work { await read() }
    }

    private func save() {
        work {
            guard let bytes = await contents() else { return }
            file = SavedFile(bytes)
            saving = true
        }
    }

    private func work(_ job: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await job()
            isBusy = false
        }
    }
}

public enum ReadableFile {
    private static let endings: Set<String> = ["pdf", "epub", "docx", "txt", "md", "markdown", "html", "htm"]

    public static func opens(_ name: String) -> Bool { endings.contains((name as NSString).pathExtension.lowercased()) }
}
