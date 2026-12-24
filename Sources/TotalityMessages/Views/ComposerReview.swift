import AVFoundation
import SwiftUI
import TotalityUI
import UniformTypeIdentifiers

extension ChatModel {
    func attachPhoto(_ data: Data, type: String? = nil) {
        let suffix = type.flatMap { UTType($0)?.preferredFilenameExtension }
        let name = "Photo \(delivery.items.count + 1)" + (suffix.map { "." + $0 } ?? "")
        delivery.add(name: name, data: data, kind: .photo)
    }

    func attachFile(_ url: URL, video: Bool = false) async {
        do {
            let store = delivery.store
            let (name, bytes, kind) = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    if video { VideoFiles.remove(url) }
                }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let kind: DraftAttachment.Kind = video ? .video : .file(mime)
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    try kind.validate(size)
                }
                let source: URL
                if video {
                    guard let store else { throw MessagesError.notSignedIn }
                    source = try store.takeVideo(url)
                } else {
                    source = url
                }
                defer { if video { VideoFiles.remove(source) } }
                if video {
                    let seconds = try await AVURLAsset(url: source).load(.duration).seconds
                    guard seconds.isFinite, seconds > 0, seconds <= VideoPrep.longest + 0.5 else {
                        throw MessagesError.failed("Videos can be up to a minute long.")
                    }
                }
                let file = try FileHandle(forReadingFrom: source)
                defer { try? file.close() }
                let bytes = try file.read(upToCount: kind.limit + 1) ?? Data()
                try kind.validate(bytes.count)
                return (video ? "Video.\(url.pathExtension)" : url.lastPathComponent, bytes, kind)
            }.value
            guard !Task.isCancelled else { return }
            delivery.add(name: name, data: bytes, kind: kind)
        } catch let error as MessagesError { notice = error.message }
        catch { notice = "Couldn’t open \(url.lastPathComponent)." }
    }
}

struct ComposerStrip: View {
    let model: ChatModel
    let busy: Bool
    private var delivery: ComposerDelivery { model.delivery }

    var body: some View {
        if let error = delivery.storageError { Banner(text: error) }
        if !delivery.items.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: Space.s2) {
                    ForEach(delivery.items) { item in
                        HStack(spacing: Space.s3) {
                            AttachmentLabel(item: item, store: delivery.store, status: status(item), failed: item.failure != nil)
                                .frame(maxWidth: Metric.tabItemWidth + Space.s8 * 2, alignment: .leading)
                            if delivery.active == item.id {
                                chipButton("Cancel \(item.name)", "xmark") { delivery.cancel() }
                            } else {
                                if item.failure != nil, !item.mayHaveSent {
                                    chipButton("Try \(item.name) again", "arrow.clockwise") {
                                        Task { await model.sendAttachments([item.id], reply: model.replyingTo?.id) }
                                    }.disabled(busy)
                                }
                                chipButton("Remove \(item.name)", "xmark") { delivery.discard(item.id) }.disabled(busy)
                            }
                        }
                        .font(Typeface.callout)
                        .padding(Space.s4)
                        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            }
            .scrollIndicators(.hidden)
            .foregroundStyle(Theme.current.textPrimary.color)
        }
    }

    /// A plain mark: the card it sits on is already raised.
    private func chipButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Typeface.caption.weight(.semibold))
                .foregroundStyle(Theme.current.textSecondary.color)
        }
        .buttonStyle(.plain)
        .touchTarget()
        .accessibilityLabel(title)
    }

    private func status(_ item: DraftAttachment) -> String? {
        if delivery.active == item.id {
            return delivery.progress.map { "Uploading, \($0.formatted(.percent.precision(.fractionLength(0))))" } ?? "Uploading…"
        }
        return item.failure
    }
}

/// What's being sent: the picture itself, or a mark for a video or file, with its name and one line under
/// it, which is the size until there's something else to say.
private struct AttachmentLabel: View {
    let item: DraftAttachment
    let store: ComposerStore?
    var status: String?
    var failed = false
    var side = Space.s7
    @State private var picture: CGImage?

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Group {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(width: side, height: side)
            .background(theme.highlight.color)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(verbatim: item.name).font(Typeface.callout).lineLimit(1).truncationMode(.middle)
                Text(status ?? ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
                    .font(Typeface.caption).monospacedDigit()
                    .foregroundStyle((failed ? theme.danger : theme.textSecondary).color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: item.id) {
            guard case .photo = item.kind, let store else { return }
            let (id, pixels) = (item.id, Int(side * 3))
            picture = await Task.detached { (try? store.payload(id)).flatMap { PhotoPrep.picture($0, side: pixels) } }.value
        }
    }

    private var symbol: String {
        switch item.kind {
        case .photo: "photo"
        case .video: "video"
        case .file: "doc"
        }
    }
}

struct ComposerReview: View {
    let title: String
    let text: String
    let items: [DraftAttachment]
    let store: ComposerStore?
    let send: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Space.s4) {
            Text("Send to \(title)?").font(Typeface.title).multilineTextAlignment(.center)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !text.isEmpty { Text(verbatim: text).font(Typeface.body) }
                    ForEach(items) { item in
                        AttachmentLabel(item: item, store: store, side: Space.s8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s4)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
            }
            VStack(spacing: Space.s2) {
                HeaderPill("Send", isProminent: true, expands: true) { dismiss(); send() }
                HeaderPill("Keep editing", expands: true) { dismiss() }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s4)
        // Clear of the sheet's grab handle.
        .padding(.top, Space.s3)
        .background { Backdrop() }
        .halfSheet()
    }
}

struct ReceivedFile: View {
    let model: ChatModel
    let message: ChatMessage
    @State private var document: AttachmentDocument?
    @State private var exporting = false
    @State private var loading = false

    private var name: String { (message.body as NSString).lastPathComponent }

    /// What the Reader opens, by the name the file came with.
    static func isReadable(_ name: String) -> Bool {
        ["pdf", "epub", "docx", "txt", "md", "markdown", "html", "htm"].contains((name as NSString).pathExtension.lowercased())
    }

    var body: some View {
        Group {
            if model.outbox?.readerReceiver != nil, Self.isReadable(name) {
                Menu {
                    Button("Open in Reader", systemImage: "book", action: read)
                    Button("Save to Files", systemImage: "folder", action: save)
                } label: { label } primaryAction: { read() }
                    .menuIndicator(.hidden)
                    .accessibilityHint("Opens in the Reader")
            } else {
                Button(action: save) { label }
            }
        }
        .buttonStyle(.plain)
        .disabled(loading || message.state != .sent)
        .fileExporter(isPresented: $exporting, document: document, contentType: .data,
                      defaultFilename: (message.body as NSString).lastPathComponent) { result in
            document = nil
            if case .failure = result { model.notice = "Couldn’t save the file." }
        }
    }

    private var label: some View {
        HStack(spacing: Space.s2) {
            if loading { ProgressView() } else { Image(systemName: Self.isReadable(name) ? "book.closed" : "doc") }
            Text(verbatim: message.body).font(Typeface.callout).multilineTextAlignment(.leading)
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    private func read() {
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            _ = await model.outbox?.openInReader(message, named: name, from: model)
        }
    }

    private func save() {
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            if let bytes = await model.downloadFile(message) {
                document = AttachmentDocument(bytes: bytes)
                exporting = true
            }
        }
    }
}

private struct AttachmentDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadUnknown) }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}
