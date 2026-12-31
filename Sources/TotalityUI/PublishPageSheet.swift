import SwiftUI
import TotalityCore
import TotalityUI

/// Publishing a group doc to the web (docs/publishing-spec.md; databases mockup screens 22–24). The page is a public,
/// unencrypted copy made on this phone; the doc itself stays end to end encrypted.
public struct PublishPageSheet<Preview: View>: View {
    let docID: UUID
    let title: String
    let groupName: String
    let canPublish: Bool
    let service: any PublishingService
    /// What becomes public and what stays private.
    let warning: String
    let previewText: (String) -> Preview
    /// The doc's text as it would go public, synced blocks included; nil while unsaved typing is still sending.
    let makeBody: () async -> String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var status: PublishedPageStatus?
    @State private var loaded = false
    @State private var preview: String?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmingUnpublish = false
    @State private var copied = false

    public init(docID: UUID, title: String, groupName: String, canPublish: Bool, service: any PublishingService,
                warning: String, @ViewBuilder preview: @escaping (String) -> Preview, makeBody: @escaping () async -> String?) {
        self.docID = docID
        self.title = title
        self.groupName = groupName
        self.canPublish = canPublish
        self.service = service
        self.warning = warning
        previewText = preview
        self.makeBody = makeBody
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem {
                        ProblemCard("Couldn’t publish", systemImage: "exclamationmark.triangle", detail: problem)
                    }
                    if !loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(Space.s6)
                    } else if let status {
                        published(status)
                    } else if canPublish {
                        unpublished
                    } else {
                        Text("Only admins can publish this doc.")
                            .font(Typeface.callout)
                            .itemCard()
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .sheetHeader(status == nil ? "Publish to the web" : "Public page", close: "Done", onClose: { dismiss() })
            .confirmationDialog("Unpublish this page?", isPresented: $confirmingUnpublish, titleVisibility: .visible) {
                Button("Unpublish", role: .destructive) { Task { await unpublish() } }
            } message: {
                Text("The link will stop working. It can’t remove copies that readers have saved.")
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var unpublished: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(Typeface.title)
            Text(groupName).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            if let preview {
                previewText(preview.isEmpty ? " " : preview)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
        consequence(warning)
        HeaderPill(isBusy ? "Publishing…" : "Publish", isProminent: true, expands: true) { Task { await publish() } }
            .disabled(preview?.isEmpty ?? true)
    }

    @ViewBuilder private func published(_ status: PublishedPageStatus) -> some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Label("Public on the web", systemImage: "globe").font(Typeface.headline)
            Text(status.url.absoluteString)
                .font(Typeface.callout)
                .textSelection(.enabled)
            Text("Updated \(status.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
        HStack(spacing: Space.s2) {
            HeaderPill(copied ? "Copied" : "Copy link", systemImage: "doc.on.doc", expands: true) { copy(status.url) }
            HeaderPill("Open", systemImage: "safari", expands: true) { openURL(status.url) }
        }
        if status.mine {
            consequence("The public page changes only when you update it.")
            HeaderPill(isBusy ? "Updating…" : "Update public page", systemImage: "arrow.clockwise", expands: true) {
                Task { await update() }
            }
            HeaderPill("Unpublish", systemImage: "eye.slash", expands: true) { confirmingUnpublish = true }
        } else if canPublish {
            consequence("Someone else published this page. You can unpublish it, then publish it again yourself.")
            HeaderPill("Unpublish", systemImage: "eye.slash", expands: true) { confirmingUnpublish = true }
        } else {
            consequence("Another member published this page. Admins can unpublish it.")
        }
    }

    private func consequence(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ url: URL) {
        copied = Clipboard.copy(url)
    }

    private func load() async {
        do {
            status = try await service.page(doc: docID)
            problem = nil
        } catch {
            problem = Self.message(error)
        }
        loaded = true
        if status == nil, canPublish { preview = await makeBody() ?? "" }
    }

    private func publish() async {
        guard let body = await makeBody(), !body.isEmpty else { return problem = Self.unsaved }
        isBusy = true
        defer { isBusy = false }
        do {
            try await Publishing.publish(service, doc: docID, group: groupName, title: title, body: body)
            status = try await service.page(doc: docID)
            problem = nil
        } catch {
            problem = Self.message(error)
        }
    }

    private func update() async {
        guard let body = await makeBody(), !body.isEmpty else { return problem = Self.unsaved }
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.updatePage(doc: docID, title: title, groupName: groupName, body: body)
            status = try await service.page(doc: docID)
            problem = nil
        } catch {
            problem = Self.message(error)
        }
    }

    private func unpublish() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.unpublish(doc: docID)
            status = nil
            problem = nil
            preview = await makeBody() ?? ""
        } catch {
            problem = Self.message(error)
        }
    }

    private static var unsaved: String { "Your latest typing hasn’t saved yet. Check your connection and try again." }

    private static func message(_ error: any Error) -> String {
        switch error as? PublishingError {
        case .offline: "You’re offline. Try again when you’re connected."
        case .notSignedIn: "Sign in again, then try again."
        case .alreadyPublished: "Someone already published this doc."
        case .rejected: "The page is too long, or you can no longer change it."
        default: "Something went wrong. Try again."
        }
    }
}
