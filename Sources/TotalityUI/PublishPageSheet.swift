import SwiftUI
import TotalityCore

/// Publishing a group doc to the web (docs/publishing-spec.md; databases mockup screens 22–24). The page is a public,
/// unencrypted copy made on this phone; the doc itself stays end to end encrypted.
public struct PublishPageSheet<Preview: View>: View {
    let docID: UUID
    let title: String
    let groupName: String
    let canPublish: Bool
    /// The publisher's username, which a private doc's address starts with.
    var owner = ""
    let service: any PublishingService
    /// What becomes public and what stays private.
    let warning: String
    let previewText: (String) -> Preview
    /// The doc's text as it would go public, synced blocks included; nil while unsaved typing is still sending.
    let makeBody: () async -> String?
    /// Read just before anything goes public, so a role taken away since the sheet opened can't publish.
    let refusal: @MainActor () async -> String?
    /// Inside the Publish sheet, under its Article | Web page pills, this is only the page's part.
    public var isEmbedded: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var status: PublishedPageStatus?
    @State private var loaded = false
    @State private var preview: String?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmingUnpublish = false
    @State private var copied = false

    /// An empty `groupName` is a private doc's page, which shows only who published it.
    public init(docID: UUID, title: String, groupName: String, owner: String = "", canPublish: Bool, service: any PublishingService,
                warning: String, refusal: @escaping @MainActor () async -> String? = { nil }, isEmbedded: Bool = false,
                @ViewBuilder preview: @escaping (String) -> Preview, makeBody: @escaping () async -> String?) {
        self.docID = docID
        self.title = title
        self.groupName = groupName
        self.owner = owner
        self.canPublish = canPublish
        self.service = service
        self.warning = warning
        self.refusal = refusal
        self.isEmbedded = isEmbedded
        previewText = preview
        self.makeBody = makeBody
    }

    public var body: some View {
        if isEmbedded {
            content
        } else {
            NavigationStack {
                ScrollView { content.padding(Space.s4).fitsSheet() }
                    .background(Backdrop())
                    .sheetHeader("Publish", onClose: { dismiss() })
            }
            .underGrabber()
            .presentationDragIndicator(.visible)
        }
    }

    private var content: some View {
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
        .disabled(isBusy)
        .confirmationDialog("Take down this page?", isPresented: $confirmingUnpublish, titleVisibility: .visible) {
            Button("Take down", role: .destructive) { Task { await unpublish() } }
        } message: {
            Text("The link will stop working. It can’t remove copies that readers have saved.")
        }
        .task { await load() }
    }

    @ViewBuilder private var unpublished: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(Typeface.title)
            Text(groupName.isEmpty ? "@\(owner)" : groupName).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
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
            HeaderPill(isBusy ? "Updating…" : "Update", systemImage: "arrow.clockwise", expands: true) {
                Task { await update() }
            }
            HeaderPill("Take down", systemImage: "eye.slash", expands: true) { confirmingUnpublish = true }
        } else if canPublish {
            consequence("Someone else published this page. You can take it down, then publish it again yourself.")
            HeaderPill("Take down", systemImage: "eye.slash", expands: true) { confirmingUnpublish = true }
        } else {
            consequence("Another member published this page. Admins can take it down.")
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
        if let refused = await refusal() { return problem = refused }
        do {
            try await Publishing.publish(service, doc: docID, group: groupName, owner: owner, title: title, body: body)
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
        if let refused = await refusal() { return problem = refused }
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
