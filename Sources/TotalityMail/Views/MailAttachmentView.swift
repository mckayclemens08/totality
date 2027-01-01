import PDFKit
import ImageIO
import SwiftUI
import TotalityCore
import TotalityUI

/// An attachment on a message. Opening it reads it from the store into memory, and nothing is written
/// out in readable form to show it.
struct MailAttachmentView: View {
    let attachment: MailAttachment
    let sender: CalendarFileSender
    let model: MailModel

    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @State private var checkingInvite = false
    @State private var inviteProblem: String?
    @State private var inviteRead: Task<Void, Never>?
    @State private var data: Data?
    @State private var isOpen = false

    private var systemImage: String {
        switch attachment.preview {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .text: "doc.text"
        case nil: "doc"
        }
    }

    var body: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                let invite = attachment.isCalendarInvite
                if invite {
                    fileMenu { TileIconSquare("calendar", color: theme.gold.color) }
                } else {
                    TileIconSquare(systemImage, color: theme.clay.color).tappable(toggle)
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    filename
                    if !invite { fileSize }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .tappable {
                    if invite, let review = calendarHandoffs.reviewInvite { reviewInvite(review) }
                    else { toggle() }
                }
                if invite, let review = calendarHandoffs.reviewInvite {
                    if checkingInvite { ProgressView() }
                    else { HeaderPill("Add") { reviewInvite(review) }.accessibilityLabel("Review and add to Calendar") }
                }
                if !invite {
                    fileMenu { Image(systemName: "chevron.right").font(Typeface.caption).fixedIcon() }
                }
            }
            .frame(minHeight: Space.s8 - Space.s1)
            if attachment.preview == nil && !attachment.isCalendarInvite {
                Text("This kind of file can't be previewed.")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let inviteProblem {
                Text(inviteProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
            }
            if isOpen, let data {
                MailAttachmentPreview(kind: attachment.preview, data: data)
            }
        }
        .onDisappear { inviteRead?.cancel() }
    }

    private func fileMenu<Icon: View>(@ViewBuilder icon: @escaping () -> Icon) -> some View {
        ReceivedFileMenu(attachment.name, read: model.canSaveToReader ? {
            if let kept = await model.saveToReader(attachment) { await model.openInReader(kept) }
        } : nil, contents: { await model.data(of: attachment) }) { isBusy in
            Group {
                if isBusy { ProgressView() } else { icon() }
            }
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("What to do with \(attachment.name)")
    }

    private func reviewInvite(_ review: @escaping @MainActor (Data, CalendarFileSender) -> Bool) {
        guard !checkingInvite else { return }
        checkingInvite = true
        inviteProblem = nil
        inviteRead = Task {
            defer { checkingInvite = false }
            let bytes = await model.calendarInviteData(attachment)
            guard !Task.isCancelled else { return }
            if let bytes {
                if !review(bytes, sender) { inviteProblem = "Calendar isn’t available right now." }
            } else {
                inviteProblem = "This invite couldn’t be read. Try again."
            }
        }
    }

    private var filename: some View {
        Text(attachment.isCalendarInvite && attachment.name.lowercased().hasSuffix(".ics")
             ? String(attachment.name.dropLast(4)) : attachment.name)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineLimit(attachment.isCalendarInvite ? nil : 1)
            .truncationMode(.middle)
    }

    private var fileSize: some View {
        let size = attachment.size.formatted(.byteCount(style: .file))
        return Text(pageCount.map { "\($0) \($0 == 1 ? "page" : "pages") · \(size)" } ?? size)
            .font(Typeface.homeMusicArtist)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private var pageCount: Int? {
        guard attachment.preview == .pdf else { return nil }
        #if DEBUG
        if let bytes = model.sampleFiles[attachment.id] { return PDFDocument(data: bytes)?.pageCount }
        #endif
        return data.flatMap { PDFDocument(data: $0)?.pageCount }
    }

    private func toggle() {
        guard attachment.preview != nil else { return }
        if isOpen {
            withMotion(Motion.snappy) { isOpen = false }
            return
        }
        Task {
            if data == nil { data = await model.data(of: attachment) }
            if data != nil { withMotion(Motion.snappy) { isOpen = true } }
        }
    }
}

private struct MailAttachmentPreview: View {
    private static let pageHeight = Space.s8 * 6

    let kind: MailAttachment.Preview?
    let data: Data

    /// Width over height from the file's header alone, turned the way it will be drawn.
    private static func shape(_ data: Data) -> CGFloat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let turned = (facts[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return turned ? CGFloat(height) / CGFloat(width) : CGFloat(width) / CGFloat(height)
    }

    var body: some View {
        switch kind {
        case .image:
            DownsampledImage(data: data) { unreadable }
                // Its room is held before it's decoded, so nothing below moves when it lands.
                .aspectRatio(Self.shape(data), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                .accessibilityLabel("Attached image")
        case .pdf:
            if let document = PDFDocument(data: data) {
                MailPDFView(document: document)
                    .frame(height: Self.pageHeight)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
            } else {
                unreadable
            }
        case .text:
            Text(String(decoding: data, as: UTF8.self))
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textPrimary.color)
                .textSelection(.enabled)
        case nil:
            EmptyView()
        }
    }

    private var unreadable: some View {
        Text("This file couldn't be read.")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.danger.color)
    }
}

#if os(iOS)
private struct MailPDFView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}
#else
private struct MailPDFView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
#endif
