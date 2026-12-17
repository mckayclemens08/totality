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
                        HStack(spacing: Space.s2) {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                AttachmentLabel(item: item)
                                if delivery.active == item.id {
                                    if let progress = delivery.progress {
                                        ProgressView(value: progress) {
                                            Text(progress, format: .percent).font(Typeface.caption)
                                        }
                                        .tint(Theme.current.accent.color)
                                        .accessibilityLabel("Uploading \(item.name)")
                                    } else { ProgressView("Uploading…") }
                                } else if let failure = item.failure {
                                    Text(failure).font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
                                }
                            }
                            .frame(maxWidth: Metric.tabItemWidth + Space.s8, alignment: .leading)
                            if delivery.active == item.id {
                                Button("Cancel") { delivery.cancel() }
                            } else if item.failure != nil {
                                if !item.mayHaveSent {
                                    Button("Retry") {
                                        Task { await model.sendAttachments([item.id], reply: model.replyingTo?.id) }
                                    }.disabled(busy)
                                }
                                Button("Discard") { delivery.discard(item.id) }.disabled(busy)
                            } else {
                                HeaderButton("Remove \(item.name)", systemImage: "xmark") {
                                    delivery.discard(item.id)
                                }.disabled(busy)
                            }
                        }
                        .font(Typeface.callout)
                        .padding(Space.s3)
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
}

private struct AttachmentLabel: View {
    let item: DraftAttachment

    var body: some View {
        Text(verbatim: item.name).font(Typeface.callout).lineLimit(2).truncationMode(.middle)
        Text(ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
            .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }
}

struct ComposerReview: View {
    let title: String
    let text: String
    let items: [DraftAttachment]
    let send: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Space.s4) {
            Text("Send to \(title)?").font(Typeface.title)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !text.isEmpty { Text(verbatim: text).font(Typeface.body) }
                    ForEach(items) { item in
                        Label {
                            VStack(alignment: .leading, spacing: Space.s1) { AttachmentLabel(item: item) }
                        } icon: { Image(systemName: "doc") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.s4)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
                .padding(Space.s2)
            }
            HeaderPill("Send", isProminent: true) { dismiss(); send() }
            Button("Keep editing") { dismiss() }.font(Typeface.callout)
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s4)
        .background { Backdrop() }
        .presentationDetents([.medium, .large])
    }
}

struct ReceivedFile: View {
    let model: ChatModel
    let message: ChatMessage
    @State private var document: AttachmentDocument?
    @State private var exporting = false
    @State private var loading = false

    var body: some View {
        Button {
            loading = true
            Task {
                defer { loading = false }
                if let bytes = await model.downloadFile(message) {
                    document = AttachmentDocument(bytes: bytes)
                    exporting = true
                }
            }
        } label: {
            HStack(spacing: Space.s2) {
                if loading { ProgressView() } else { Image(systemName: "doc") }
                Text(verbatim: message.body).font(Typeface.callout)
            }
            .foregroundStyle(Theme.current.textPrimary.color)
            .padding(Space.s3)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        }
        .disabled(loading || message.state != .sent)
        .fileExporter(isPresented: $exporting, document: document, contentType: .data,
                      defaultFilename: (message.body as NSString).lastPathComponent) { result in
            document = nil
            if case .failure = result { model.notice = "Couldn’t save the file." }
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
