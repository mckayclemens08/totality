import SwiftUI
import TotalityCore
import TotalityUI

/// A file in a group's Docs, open on the Reader's own pages (owner, 2026-12-25: "I want to view or edit or read
/// *that* doc"). It comes sealed and stays sealed: only the pieces being read are opened, in memory. Nothing here goes
/// into the person's library unless they add it.
struct GroupFileView<Actions: View>: View {
    let attachment: GroupDocAttachment
    let title: String
    let model: ReaderModel
    var openComments: (() -> Void)? = nil
    /// What else can be done with it, in the page's one menu.
    @ViewBuilder let actions: Actions

    private enum Phase {
        case loading
        case ready(ReaderItem, ReaderFile)
        /// Not something the Reader shows, so it can only be saved.
        case other
        case failed(String)
    }

    @State private var phase = Phase.loading
    @State private var tries = 0
    @State private var savingCopy = false
    @State private var isAdding = false
    @State private var notice: String?
    @Environment(\.groupDocBlobDownloader) private var download
    @Environment(\.dismiss) private var dismiss

    /// Whether the Reader can show a file of this name.
    static func shows(_ filename: String) -> Bool {
        guard let mime = ReadableText.mime(forFilename: filename) else { return false }
        return mime == "application/pdf" || mime == ReadableText.epubMime || mime == ReadableText.wordMime
            || mime.hasPrefix("text/") || HTMLText.mimes.contains(mime) || mime.hasPrefix("image/")
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Opening")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pageHeader(onBack: { dismiss() }) { header }
            case .ready(let item, let file):
                if item.mime?.hasPrefix("image/") == true, let data = try? file.whole() {
                    DriveImage(data: data).pageHeader(onBack: { dismiss() }) { header }
                } else {
                    ReaderItemView(item: item, model: model, extraActions: AnyView(menu), isBorrowed: true)
                        .environment(\.askTotality, nil)
                }
            case .other:
                ScrollView {
                    GroupDocAttachmentCard(attachment: attachment).padding(Space.s4)
                }
                .pageHeader(onBack: { dismiss() }) { header }
            case .failed(let message):
                ScrollView {
                    ProblemCard("This file didn’t open", systemImage: "exclamationmark.triangle", detail: message) {
                        HeaderPill("Try again", isProminent: true) { tries += 1 }
                    }
                    .padding(Space.s4)
                }
                .pageHeader(onBack: { dismiss() }) { header }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .task(id: tries) { await open() }
        .sheet(isPresented: $savingCopy) {
            NavigationStack {
                ScrollView {
                    GroupDocAttachmentCard(attachment: attachment).padding(Space.s4)
                }
                .background(Backdrop())
                .sheetHeader("Save or send", close: "Done", onClose: { savingCopy = false })
            }
            .halfSheet()
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        }
    }

    private var header: some View {
        PageBar(onBack: { dismiss() }) {
            PageBarTitle(title)
        } trailing: {
            if let openComments { HeaderButton("Comments", systemImage: "bubble.left", action: openComments) }
            HeaderMenu("More", systemImage: "ellipsis") { menu }
        }
    }

    @ViewBuilder private var menu: some View {
        actions
        if case .ready(_, let file) = phase {
            Button(isAdding ? "Adding…" : "Save to my Reader", systemImage: "books.vertical") { Task { await addToReader(file) } }
                .disabled(isAdding)
        }
        Button("Save or send the file…", systemImage: "square.and.arrow.up") { savingCopy = true }
    }

    private func open() async {
        guard Self.shows(attachment.filename) else {
            phase = .other
            return
        }
        guard let download, attachment.byteCount > 0 else {
            phase = .failed(attachment.byteCount > 0 ? "It can’t be downloaded right now." : "It’s empty.")
            return
        }
        if case .failed = phase { phase = .loading }
        do {
            let file = try await Self.file(attachment, download: download)
            let item = ReaderItem(
                id: attachment.lineage ?? attachment.id, kind: .file, title: title, collection: nil, mime: ReadableText.mime(forFilename: attachment.filename),
                byteCount: file.count, createdAt: Date(), updatedAt: Date(), listenPosition: 0
            )
            model.borrowed.insert(item.id)
            try await model.vault.hold(item, file: file)
            guard !Task.isCancelled else { return }
            phase = .ready(item, file)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error is URLError ? "Check your connection and try again." : "It couldn’t be opened. Try again.")
        }
    }

    /// The sealed file, read a piece at a time. What came down is kept, still sealed, until Totality next starts.
    private static func file(
        _ attachment: GroupDocAttachment, download: @escaping @Sendable (String) async throws -> Data
    ) async throws -> ReaderFile {
        let place = GroupDocAttachmentCrypto.fetchedPlace(of: attachment)
        if let kept = try? await checked(place, attachment) { return kept }
        let sealed = try await GroupDocAttachmentCrypto.fetch(attachment, piece: download)
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: sealed, to: place)
        do {
            return try await checked(place, attachment)
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    private static func checked(_ place: URL, _ attachment: GroupDocAttachment) async throws -> ReaderFile {
        try await Task.detached(priority: .userInitiated) {
            let reader = try ChunkedCipher.Reader(
                file: place, key: try attachment.objectKey(), objectID: attachment.id, keepChunks: ReaderFile.piecesKept
            )
            try reader.verifyAll()
            return ReaderFile(pieces: reader)
        }.value
    }

    private func addToReader(_ file: ReaderFile) async {
        isAdding = true
        defer { isAdding = false }
        do {
            if let left = await model.storageLeft?(), file.count > left { throw ReaderError.storageFull }
            let item = try await model.vault.importFile(file, filename: attachment.filename)
            await model.load()
            notice = "\(item.displayTitle) is in your Reader now."
        } catch let error as ReaderError {
            notice = error.message
        } catch {
            notice = "This couldn’t be added. Try again."
        }
    }
}
