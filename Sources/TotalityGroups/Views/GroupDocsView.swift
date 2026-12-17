import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// The Docs tab inside a group: lists readable encrypted docs and lists, handles host creation,
/// encrypted file uploads, and opens each item via `GroupDocHosting`.
struct GroupDocsView: View {
    @Bindable var model: GroupsModel
    let group: Group

    @State private var showingNew = false
    @State private var pendingKind: PendingKind?
    private struct PendingKind: Identifiable {
        let kind: GroupDocKind
        var id: String { kind.rawValue }
    }
    @State private var draftTitle = ""
    @State private var creatingDoc = false
    @State private var pendingFilePick = false
    @State private var pickingFile = false
    @State private var openedDoc: OpenedGroupDoc?
    @State private var openError: String?
    @State private var showingAccess = false
    @State private var requests: [GroupDocAccessRequest] = []

    private struct OpenedGroupDoc: Identifiable {
        let doc: GroupDoc
        let replay: GroupDocReplay
        let accessLevel: Int
        var id: String { doc.room }
    }

    private var canCreate: Bool {
        model.canCreateDocs(in: group)
    }

    private var uploadState: GroupDocUploadState? {
        model.docUploadState[group.room]
    }

    private var listState: GroupDocsListState {
        model.docsLoadState[group.room] ?? .loading
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                header

                ForEach(requests) { request in
                    requestCard(request)
                }

                if let uploadState {
                    uploadCard(uploadState)
                }

                if let openError {
                    Text(openError)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                }

                switch listState {
                case .loading:
                    HStack {
                        Spacer(minLength: 0)
                        ProgressView("Loading documents…")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s6)

                case .error(let message):
                    ProblemCard("Couldn’t load documents", systemImage: "exclamationmark.triangle", detail: message) {
                        HeaderPill("Try again", isProminent: true) {
                            Task { await model.loadDocs(in: group) }
                        }
                    }

                case .empty:
                    EmptyCard("No documents yet", systemImage: "doc.text") {
                        if canCreate {
                            HeaderPill("+ New", isProminent: true) { showingNew = true }
                        }
                    }

                case .ready(let rows):
                    VStack(spacing: Space.s2) {
                        ForEach(rows) { row in
                            docRow(row)
                        }
                    }
                }
            }
            .padding(.bottom, Space.s6)
        }
        .refreshable {
            await model.loadDocs(in: group)
            requests = await model.reviewableRequests(in: group)
        }
        .task(id: group.room) {
            model.ensureDocPoolTopUp(in: group)
            await model.loadDocs(in: group)
            await openLinkedDoc()
            requests = await model.reviewableRequests(in: group)
        }
        .onChange(of: model.openingDoc) {
            Task { await openLinkedDoc() }
        }
        .onChange(of: model.group(group.room)?.members) {
            guard let live = model.group(group.room) else {
                openedDoc = nil
                model.docsLoadState[group.room] = nil
                return
            }
            if model.ownRole(in: live) == nil {
                openedDoc = nil
                model.docsLoadState[group.room] = nil
            }
        }
        .sheet(isPresented: $showingNew, onDismiss: {
            if pendingFilePick {
                pendingFilePick = false
                pickingFile = true
            }
        }) {
            newSheet
        }
        .sheet(item: $pendingKind) { pending in
            titlePromptSheet(for: pending.kind)
        }
        .sheet(item: $openedDoc, onDismiss: {
            showingAccess = false
            Task {
                await model.loadDocs(in: group)
                requests = await model.reviewableRequests(in: group)
            }
        }) { opened in
            openedSheet(opened)
        }
        .fileImporter(
            isPresented: $pickingFile,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                model.startFileUpload(url, in: group)
            case .failure(let error):
                openError = error.localizedDescription
            }
        }
    }

    // MARK: - Top bar & Rows

    private var header: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Text("Docs")
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if canCreate {
                HeaderPill("+ New", isProminent: true) { showingNew = true }
            }
        }
    }

    @ViewBuilder
    private func docRow(_ row: GroupDocRowItem) -> some View {
        let theme = Theme.current
        if row.canRetryIncomplete {
            HStack(spacing: Space.s3) {
                Image(systemName: row.kind.systemImage)
                    .font(Typeface.title)
                    .foregroundStyle(theme.accent.color)
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)

                Text("Couldn’t finish this doc")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)

                Spacer(minLength: 0)

                HeaderPill("Retry", isProminent: true) {
                    Task { await retryIncomplete(row.doc) }
                }
                .disabled(model.isWorking)
            }
            .itemCard()
        } else if let problem = row.problem {
            HStack(spacing: Space.s3) {
                Image(systemName: "exclamationmark.triangle")
                    .font(Typeface.title)
                    .foregroundStyle(theme.danger.color)
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(row.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(problem)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .itemCard()
        } else {
            Button {
                Task { await open(row) }
            } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: row.kind.systemImage)
                        .font(Typeface.title)
                        .foregroundStyle(theme.accent.color)
                        .frame(width: Space.s6)
                        .accessibilityHidden(true)

                    Text(row.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    if row.restricted {
                        Text("Restricted")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.horizontal, Space.s2)
                            .padding(.vertical, Space.s1)
                            .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                    }

                    Image(systemName: "chevron.right")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityHidden(true)
                }
                .itemCard()
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Upload Card

    @ViewBuilder
    private func uploadCard(_ state: GroupDocUploadState) -> some View {
        let theme = Theme.current
        switch state {
        case .uploading(_, let filename, let progress):
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(spacing: Space.s3) {
                    Text("Uploading \(filename)")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(percent)%")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(theme.accent.color)
                HStack {
                    Spacer(minLength: 0)
                    HeaderPill("Cancel upload") {
                        model.cancelUpload(in: group)
                    }
                    .disabled(progress >= 1)
                }
            }
            .itemCard()

        case .failed(_, let filename, _, _, _):
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("\(filename) couldn’t upload. The original is still on your phone.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s2) {
                    HeaderPill("Retry upload", isProminent: true) {
                        model.startRetryUpload(in: group)
                    }
                    HeaderPill("Dismiss") {
                        model.dismissUploadFailure(in: group)
                    }
                }
            }
            .itemCard()
        }
    }

    // MARK: - New in <group name> Sheet

    private var newSheet: some View {
        let theme = Theme.current
        let hasPool = model.hasAvailablePoolRoom(in: group)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !hasPool {
                        Text(GroupsModel.poolEmptyMessage)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .itemCard()
                    }

                    newOptionRow(
                        title: "Document",
                        subtitle: "Start a Reader doc",
                        systemImage: "doc.text",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .reader)
                    }

                    newOptionRow(
                        title: "List",
                        subtitle: "Track tasks",
                        systemImage: "checklist",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .list)
                    }

                    newOptionRow(
                        title: "Database",
                        subtitle: "Rows and views",
                        systemImage: "tablecells",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .database)
                    }

                    newOptionRow(
                        title: "Upload",
                        subtitle: "Choose a file",
                        systemImage: "arrow.up.doc",
                        disabled: !hasPool
                    ) {
                        pendingFilePick = true
                        showingNew = false
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("New in \(group.name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingNew = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func newOptionRow(
        title: String,
        subtitle: String,
        systemImage: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.title)
                    .foregroundStyle(disabled ? theme.textTertiary.color : theme.accent.color)
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(disabled ? theme.textTertiary.color : theme.textPrimary.color)
                    Text(subtitle)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .itemCard()
        }
        .buttonStyle(SoftPress())
        .disabled(disabled)
    }

    private func titlePromptSheet(for kind: GroupDocKind) -> some View {
        let heading = switch kind { case .reader: "New document"; case .list: "New list"; case .database: "New database" }
        return NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                TextField("", text: $draftTitle, prompt: placeholder("Title"))
                    .font(Typeface.body)
                    .raisedField()
                    .disabled(creatingDoc)
                Spacer()
            }
            .padding(Space.s4)
            .background(Backdrop())
            .navigationTitle(heading)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { pendingKind = nil }
                        .disabled(creatingDoc)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if creatingDoc {
                        ProgressView()
                    } else {
                        Button("Create") {
                            Task { await createAndOpen(kind: kind) }
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(creatingDoc)
        .presentationDetents([.medium])
    }

    // MARK: - Doc Host Dispatch

    @ViewBuilder
    private func openedSheet(_ opened: OpenedGroupDoc) -> some View {
        NavigationStack {
            SwiftUI.Group {
                if let kind = opened.doc.docKind, let host = model.docHosts[kind] {
                    host.view(
                        room: opened.doc.room,
                        accessLevel: opened.accessLevel,
                        replay: opened.replay,
                        postMutation: { payload in
                            try await model.postDocMutation(payload, in: opened.doc, group: group)
                        },
                        postComment: { payload in
                            try await model.postDocCommentPayload(payload, in: opened.doc, group: group)
                        }
                    )
                    .environment(\.groupDocBlobDownloader) { location in
                        try await model.downloadAttachment(from: location)
                    }
                } else {
                    ProblemCard(
                        "Couldn’t open document",
                        systemImage: "exclamationmark.triangle",
                        detail: "This item’s viewer isn’t available right now."
                    )
                    .padding(Space.s4)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { openedDoc = nil }
                }
                if let link = model.link(to: opened.doc, in: group) {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: link) { Label("Share link", systemImage: "link") }
                    }
                }
                if model.canManageAccess(of: opened.doc, in: model.group(group.room) ?? group, accessLevel: opened.accessLevel) {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Access") { showingAccess = true }
                    }
                }
            }
            .navigationDestination(isPresented: $showingAccess) {
                DocumentAccessView(model: model, group: model.group(group.room) ?? group, doc: opened.doc)
            }
        }
    }

    private func open(_ row: GroupDocRowItem) async {
        do {
            openError = nil
            let live = try await model.openDocState(row.doc, in: group)
            openedDoc = OpenedGroupDoc(
                doc: row.doc,
                replay: live.state.replay,
                accessLevel: live.accessLevel
            )
        } catch {
            openError = GroupsModel.describe(error)
        }
    }

    private func requestCard(_ request: GroupDocAccessRequest) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            PersonFace(photo: nil, name: request.username, diameter: Metric.headerButton)
            Text("@\(request.username) asked for access")
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            HeaderPill("Review", isProminent: true) {
                Task { await review(request) }
            }
        }
        .itemCard()
    }

    private func review(_ request: GroupDocAccessRequest) async {
        guard let live = model.group(group.room),
              let doc = model.docs(of: live).first(where: { $0.room == request.room }) else { return }
        do {
            let opened = try await model.openDocState(doc, in: live)
            openedDoc = OpenedGroupDoc(doc: doc, replay: opened.state.replay, accessLevel: opened.accessLevel)
            showingAccess = true
        } catch {
            openError = GroupsModel.describe(error)
        }
    }

    /// Opens the doc a private link pointed at, once it's in this group's list.
    private func openLinkedDoc() async {
        guard let room = model.openingDoc, let live = model.group(group.room),
              let doc = model.docs(of: live).first(where: { $0.room == room }) else { return }
        model.openingDoc = nil
        do {
            let opened = try await model.openDocState(doc, in: live)
            openedDoc = OpenedGroupDoc(doc: doc, replay: opened.state.replay, accessLevel: opened.accessLevel)
        } catch {
            openError = GroupsModel.describe(error)
        }
    }

    private func retryIncomplete(_ doc: GroupDoc) async {
        openError = nil
        if let room = await model.retryIncompleteDoc(doc, in: group),
           let liveGroup = model.group(group.room),
           let liveDoc = model.docs(of: liveGroup).first(where: { $0.room == room }),
           let live = try? await model.openDocState(liveDoc, in: liveGroup) {
            openedDoc = OpenedGroupDoc(
                doc: liveDoc,
                replay: live.state.replay,
                accessLevel: live.accessLevel
            )
        } else if let notice = model.notice {
            openError = notice
        }
    }

    private func createAndOpen(kind: GroupDocKind) async {
        guard !creatingDoc else { return }
        creatingDoc = true
        defer { creatingDoc = false }
        openError = nil
        let title = draftTitle
        if let room = await model.createHostedDoc(kind: kind, title: title, in: group) {
            pendingKind = nil
            if let liveGroup = model.group(group.room),
               let doc = model.docs(of: liveGroup).first(where: { $0.room == room }),
               let live = try? await model.openDocState(doc, in: liveGroup) {
                openedDoc = OpenedGroupDoc(
                    doc: doc,
                    replay: live.state.replay,
                    accessLevel: live.accessLevel
                )
            }
        } else {
            openError = model.notice
            pendingKind = nil
        }
    }
}

extension GroupDocKind: Identifiable {
    public var id: String { rawValue }
}
