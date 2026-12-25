import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Choosing files from the Files app, the one way every module does it. A file that can't be opened says
    /// so here, so no screen stays silent about it.
    public func picksFiles(
        isPresented: Binding<Bool>, types: [UTType] = [.item], multiple: Bool = false,
        onPick: @escaping @MainActor ([URL]) -> Void
    ) -> some View {
        modifier(FilePicking(isPresented: isPresented, types: types, multiple: multiple, onPick: onPick))
    }

    /// Saving a file out of Totality, the one way every module does it. `onSaved` runs once it's really there.
    /// A cancelled save changes nothing, and a failed one says so here.
    public func savesFile(
        isPresented: Binding<Bool>, _ contents: SavedFile?, named name: String, type: UTType = .data,
        onDone: @escaping @MainActor () -> Void = {}, onSaved: @escaping @MainActor () -> Void = {}
    ) -> some View {
        modifier(FileSaving(isPresented: isPresented, contents: contents, name: name, type: type, onDone: onDone, onSaved: onSaved))
    }
}

/// What's written: bytes already in memory, or a file already on this iPhone.
public struct SavedFile: FileDocument, Sendable {
    public static let readableContentTypes: [UTType] = [.data]
    /// Every kind Totality saves out, so a file keeps its own ending.
    public static let writableContentTypes: [UTType] = [
        .data, .pdf, .plainText, .vCard, .zip, .commaSeparatedText,
        UTType(filenameExtension: "docx") ?? .data, UTType(filenameExtension: "md") ?? .plainText,
    ]
    private enum Contents: Sendable { case data(Data), file(URL) }
    private let contents: Contents

    public init(_ data: Data) { contents = .data(data) }
    public init(contentsOf file: URL) { contents = .file(file) }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadUnknown) }
        contents = .data(data)
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch contents {
        case .data(let data): FileWrapper(regularFileWithContents: data)
        case .file(let url): try FileWrapper(url: url)
        }
    }
}

private struct FilePicking: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let multiple: Bool
    let onPick: @MainActor ([URL]) -> Void
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            // iOS opens only the last picker on a view, so each has a view of its own and a screen can have several.
            .background {
                Color.clear.fileImporter(isPresented: $isPresented, allowedContentTypes: types, allowsMultipleSelection: multiple) { result in
                    switch result {
                    case .success(let urls): if !urls.isEmpty { onPick(urls) }
                    case .failure: failed = true
                    }
                }
            }
            .alert(multiple ? "Couldn’t open those files" : "Couldn’t open that file", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }
}

private struct FileSaving: ViewModifier {
    @Binding var isPresented: Bool
    let contents: SavedFile?
    let name: String
    let type: UTType
    let onDone: @MainActor () -> Void
    let onSaved: @MainActor () -> Void
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .fileExporter(isPresented: $isPresented, document: contents, contentTypes: [type], defaultFilename: name) { result in
                onDone()
                switch result {
                case .success: onSaved()
                case .failure: failed = true
                }
            } onCancellation: {
                onDone()
            }
            .alert("Couldn’t save the file", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }
}
