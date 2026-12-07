import PDFKit
import SwiftUI
import TotalityCore
import TotalityUI

/// An attachment on a message. Opening it reads it from the store into memory, and nothing is written
/// out in readable form to show it.
struct MailAttachmentView: View {
    let attachment: MailAttachment
    let model: MailModel

    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @State private var checkingInvite = false
    @State private var inviteProblem: String?
    @State private var inviteRead: Task<Void, Never>?
    @State private var data: Data?
    @State private var isOpen = false
    @State private var readerReceipt: ContentRef?
    @State private var confirmingReaderSave = false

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
                Image(systemName: systemImage)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        filename
                        fileSize
                    }
                    VStack(alignment: .leading, spacing: Space.s1) {
                        filename
                        fileSize
                    }
                }
                if model.canSaveToReader {
                    Button {
                        Task {
                            if let receipt = await model.saveToReader(attachment) {
                                readerReceipt = receipt
                                confirmingReaderSave = true
                            }
                        }
                    } label: {
                        Image(systemName: "text.book.closed")
                            .font(Typeface.body)
                            .foregroundStyle(theme.accent.color)
                            .frame(width: Space.s6, height: Space.s6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSavingToReader(attachment))
                    .accessibilityLabel("Save \(attachment.name) to the Reader")
                }
            }
            .contentShape(Rectangle())
            .tappable(toggle)
            if attachment.preview == nil {
                Text("This kind of file can't be previewed.")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if attachment.isCalendarInvite, let review = calendarHandoffs.reviewInvite {
                if checkingInvite { ProgressView("Opening calendar invite…").font(Typeface.caption) }
                else { HeaderPill("Review & add to Calendar", systemImage: "plus", isProminent: true) { reviewInvite(review) } }
                if let inviteProblem {
                    Text(inviteProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
            }
            if isOpen, let data {
                MailAttachmentPreview(kind: attachment.preview, data: data)
            }
        }
        .onDisappear { inviteRead?.cancel() }
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .alert("Saved to Reader", isPresented: $confirmingReaderSave, presenting: readerReceipt) { receipt in
            Button("Open in Reader") { Task { await model.openInReader(receipt) } }
            Button("Done", role: .cancel) {}
        }
    }

    private func reviewInvite(_ review: @escaping @MainActor (Data) -> Bool) {
        guard !checkingInvite else { return }
        checkingInvite = true
        inviteProblem = nil
        inviteRead = Task {
            defer { checkingInvite = false }
            let bytes = await model.calendarInviteData(attachment)
            guard !Task.isCancelled else { return }
            if let bytes {
                if !review(bytes) { inviteProblem = "Calendar isn’t available right now." }
            } else {
                inviteProblem = "This invite couldn’t be read. Try again."
            }
        }
    }

    private var filename: some View {
        Text(attachment.name)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var fileSize: some View {
        Text(attachment.size.formatted(.byteCount(style: .file)))
            .font(Typeface.tileDetail)
            .foregroundStyle(Theme.current.textSecondary.color)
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

    var body: some View {
        switch kind {
        case .image:
            if let image = Image(mailData: data) {
                image
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                    .accessibilityLabel("Attached image")
            } else {
                unreadable
            }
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

private extension Image {
    init?(mailData data: Data) {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #endif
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
