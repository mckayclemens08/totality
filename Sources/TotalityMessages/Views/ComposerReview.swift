import AVFoundation
import SwiftUI
import TotalityCore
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

    // During upload each failed tile already has its retry label and accessible reason.
    var failureDetail: String? {
        delivery.active == nil ? delivery.items.compactMap(\.failure).first : nil
    }

    var body: some View {
        if let error = delivery.storageError { Banner(text: error) }
        if !delivery.items.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: Space.s2) {
                    ForEach(delivery.items) { item in
                        AttachmentTile(
                            item: item, store: delivery.store, status: status(item), failed: item.failure != nil,
                            isBusy: busy,
                            onRemove: { if delivery.active == item.id { delivery.cancel() } else { delivery.discard(item.id) } },
                            canRemove: delivery.active == item.id || !busy,
                            onRetry: item.failure == nil || item.mayHaveSent || delivery.active == item.id ? nil : {
                                Task { await model.sendAttachments([item.id], reply: model.replyingTo?.id) }
                            }
                        )
                    }
                }
                .padding(Space.s4)
            }
            .scrollIndicators(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            if let reason = failureDetail {
                Text(reason).font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s5)
            }
        }
    }

    private func status(_ item: DraftAttachment) -> String? {
        if item.waiting != nil || delivery.active == item.id, model.outbox?.isOnline == false { return "Sends when you’re online" }
        if delivery.active == item.id {
            return delivery.progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Sending"
        }
        return item.waiting == nil ? item.failure : "Waiting to send"
    }
}

/// One thing being sent: its picture, a cross to take it out, and how far it's got or what went wrong.
private struct AttachmentTile: View {
    let item: DraftAttachment
    let store: ComposerStore?
    let status: String?
    let failed: Bool
    let isBusy: Bool
    let onRemove: () -> Void
    let canRemove: Bool
    let onRetry: (() -> Void)?
    @State private var picture: CGImage?

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        ZStack {
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFill()
            } else {
                VStack(spacing: Space.s1) {
                    Image(systemName: item.symbol).font(Typeface.title).foregroundStyle(theme.textSecondary.color)
                    Text(verbatim: item.displayName).font(Typeface.micro).foregroundStyle(theme.textPrimary.color)
                        .lineLimit(2).multilineTextAlignment(.center)
                }
                .padding(Space.s2)
            }
        }
        .frame(width: Metric.attachment, height: Metric.attachment)
        .background(theme.highlight.color)
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.displayName, status].compactMap { $0 }.joined(separator: ", "))
        .overlay(alignment: .bottom) {
            if let onRetry {
                Button(action: onRetry) { mark("Try again") }
                    .buttonStyle(SoftPress())
                    .disabled(isBusy)
                    .accessibilityLabel("Try \(item.displayName) again. \(status ?? "")")
            } else if let status {
                mark(status).accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(Typeface.micro.weight(.semibold))
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .fixedIcon()
                    .frame(width: Metric.removeButton, height: Metric.removeButton)
                    .background(PhotoOverlay.chip.color, in: Circle())
                    .padding(Space.s1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .disabled(!canRemove)
            .accessibilityLabel(status == nil || failed ? "Remove \(item.displayName)" : "Cancel \(item.displayName)")
        }
        .task(id: item.id) {
            guard case .photo = item.kind, let store else { return }
            let (id, pixels) = (item.id, Int(Metric.attachment * 3))
            picture = await Task.detached { (try? store.payload(id)).flatMap { PhotoPrep.picture($0, side: pixels) } }.value
        }
    }

    private func mark(_ words: String) -> some View {
        Text(words)
            .font(Typeface.micro)
            .monospacedDigit()
            .foregroundStyle(PhotoOverlay.ink.color)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.hairline * 3)
            .background(PhotoOverlay.backdrop.color.opacity(0.7), in: Capsule())
            .padding(Space.s1)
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
                    Image(systemName: item.symbol).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(width: side, height: side)
            .background(theme.highlight.color)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(verbatim: item.displayName).font(Typeface.callout).lineLimit(1).truncationMode(.middle)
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
}

extension DraftAttachment {
    var symbol: String {
        switch kind {
        case .photo: "photo"
        case .video: "video"
        case .file: isVoice ? "waveform" : "doc"
        }
    }

    var isVoice: Bool {
        guard case .file("audio/mp4") = kind else { return false }
        return VoiceAttachmentMeta.parse(name) != nil
    }

    var displayName: String {
        guard isVoice, let meta = VoiceAttachmentMeta.parse(name) else { return name }
        return "Voice message, " + VoiceMessageMath.format(meta.duration)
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
    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @State private var reading = false
    @State private var problem: String?

    private var name: String { (message.body as NSString).lastPathComponent }

    /// The card's name: a file that came with no words of its own reads without its extension.
    private var cardTitle: String {
        message.body == message.attachmentName ? (name as NSString).deletingPathExtension : message.body
    }

    /// "PDF, 4 pages". The pages are known once the file has been read here.
    private var cardDetail: String? { FilePages.detail(name: message.attachmentName ?? name, id: message.id) }

    var body: some View {
        VStack(alignment: message.isOwn ? .trailing : .leading, spacing: Space.s1) {
            file
            if name.lowercased().hasSuffix(".ics"), let review = calendarHandoffs.reviewInvite {
                if reading {
                    ProgressView()
                } else {
                    HeaderPill("Add") { addToCalendar(review) }
                        .accessibilityLabel("Review and add to Calendar")
                        .disabled(message.state != .sent)
                }
            }
            if let problem {
                Text(problem).font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
            }
        }
    }

    private var file: some View {
        ReceivedFileMenu(name, opensOnTap: true, read: model.outbox?.readerReceiver == nil ? nil : {
            _ = await model.outbox?.openInReader(message, named: name, from: model)
        }, contents: { await model.downloadFile(message) }) { isBusy in
            HStack(spacing: Space.s3) {
                Group {
                    if isBusy { ProgressView() } else { Image(systemName: ReadableFile.opens(name) ? "book.closed" : "doc.text") }
                }
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.bg.color)
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .background(Theme.current.clay.color, in: RoundedRectangle(cornerRadius: Radius.sm))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(verbatim: cardTitle).font(Typeface.callout.weight(.semibold))
                    if let cardDetail {
                        Text(cardDetail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                }
                .multilineTextAlignment(.leading)
            }
            .foregroundStyle(Theme.current.textPrimary.color)
            .padding(Space.s3)
            .padding(.trailing, Space.s3)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        }
        .disabled(message.state != .sent)
    }

    /// A chat gives no email address, so the Calendar never takes an answer from one as a guest's.
    private func addToCalendar(_ review: @escaping @MainActor (Data, CalendarFileSender) -> Bool) {
        reading = true
        problem = nil
        Task {
            defer { reading = false }
            guard let data = await model.downloadFile(message) else {
                problem = "This invite couldn’t be read. Try again."
                return
            }
            let sender = CalendarFileSender(
                address: nil, name: message.isOwn ? "you" : MessagesUsername.display(message.sender),
                source: message.matrixEventID.map { .chat(AppointmentSource(chatID: model.chatID, title: model.title, messageID: $0)) }
            )
            if !review(data, sender) { problem = "Calendar isn’t available right now." }
        }
    }
}

/// What a file card says under its name. Page counts of the PDFs read since the app opened, held in memory only.
@MainActor
enum FilePages {
    private static var known: [String: Int] = [:]

    static func note(_ data: Data, id: String) {
        guard data.starts(with: Data("%PDF".utf8)), let provider = CGDataProvider(data: data as CFData),
              let pages = CGPDFDocument(provider)?.numberOfPages, pages > 0
        else { return }
        known[id] = pages
    }

    static func detail(name: String, id: String) -> String? {
        let kind = (name as NSString).pathExtension.uppercased()
        var pages = known[id]
        #if DEBUG
        if id == "c2" { pages = 4 }
        #endif
        let count = pages.map { $0 == 1 ? "1 page" : "\($0) pages" }
        let parts = [kind.isEmpty ? nil : kind, count].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
