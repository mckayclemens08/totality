import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// Writing a message: a new one, a reply, a forward, or a draft picked up again. It saves itself as a
/// draft while it's written, and only a press on Send sends, after a few seconds to Undo.
struct MailComposeView: View {
    private static let bodyHeight = Space.s8 * 2
    private static let mostSuggestions = 5

    @Bindable var composer: MailComposer
    var includesCalendarDetails = false
    let onClose: () -> Void

    #if os(iOS)
    @State private var editor = MailTextCoordinator()
    @State private var preview = false
    #endif
    @State private var showingRoute = false
    @State private var importing = false
    @State private var confirmingDiscard = false
    @State private var remindDraft: RemindMeDraft?
    @FocusState private var focus: Focus?
    @State private var choosingPhotos = false
    @State private var choosingReader = false
    @ScaledMetric(relativeTo: .caption2) private var labelWidth = Space.s7 + Space.s2
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mentionSuggestions) private var mentionSource

    enum Focus: Hashable {
        case field(MailField), subject, body
    }

    private var calendarRoutePreview: String {
        if let sender = composer.sender { return "\(OutsideWording.sendingThrough(sender.provider)) Calendar guests aren’t changed." }
        return "Totality-to-Totality mail is sealed on your device. Outside email isn’t end-to-end encrypted. Calendar guests aren’t changed."
    }

    private var title: String {
        switch composer.draft.origin?.kind {
        case .reply: "Reply"
        case .forward: "Forward"
        case nil: "New mail"
        }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                header
                content
            }
            .background(Backdrop())
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        .tint(theme.accent.color)
        .interactiveDismissDisabled(isBusy)
        .motion(Motion.snappy, value: composer.phase)
        .task(id: composer.draft) {
            try? await Task.sleep(for: MailTiming.autosave)
            if !Task.isCancelled { await composer.autosave() }
        }
        .onDisappear {
            Task { await composer.close() }
        }
        .picksFiles(isPresented: $importing, multiple: true) { attach($0) }
        .photoChooser(isPresented: $choosingPhotos, kinds: .photosAndVideos, limit: 10) { attach($0) }
        .sheet(isPresented: $choosingReader) {
            ReaderAttachmentSheet(composer: composer)
        }
        .confirmationDialog("Discard this draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard draft", role: .destructive) {
                Task {
                    await composer.discard()
                    onClose()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its words and files are deleted from this device and your others.")
        }
        .sheet(item: $remindDraft) { draft in
            RemindMeSheet(draft: draft) { remindDraft = nil }
        }
    }

    private var isBusy: Bool {
        switch composer.phase {
        case .holding, .sending: true
        default: false
        }
    }

    @ViewBuilder private var content: some View {
        switch composer.phase {
        case .finished(let result):
            MailSendOutcomeView(result: result) { composer.keepWriting() }
        case .discarded:
            Color.clear
        case .writing, .holding, .sending:
            form
                .disabled(composer.phase != .writing)
                .safeAreaInset(edge: .bottom) { sendingBar }
        }
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            Group {
                if composer.phase == .writing {
                    HeaderButton("Back", systemImage: "chevron.left", action: onClose)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(title)
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)

            Group {
                switch composer.phase {
                case .writing:
                    HStack(spacing: Space.s2) {
                        HeaderButton("Remind me to send", systemImage: "clock") {
                            Task {
                                let draft = composer.prospectiveDraft
                                guard !draft.isEmpty, await composer.model.saveForReminder(draft),
                                      composer.phase == .writing else {
                                    composer.problem = "Save a draft before setting a reminder."
                                    return
                                }
                                let subject = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                                remindDraft = RemindMeDraft(
                                    target: NotificationTarget(module: .mail, kind: "draft", item: draft.id.uuidString),
                                    title: subject.isEmpty ? "Send draft" : "Send: \(subject)",
                                    source: "Mail · Draft"
                                )
                            }
                        }
                    }
                case .finished, .discarded:
                    HeaderPill("Done", isProminent: true, action: onClose)
                case .holding, .sending:
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: Metric.headerButton)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    // MARK: The form

    private var form: some View {
        let theme = Theme.current
        return ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                if let problem = composer.problem {
                    MailStrip(systemImage: "exclamationmark.triangle", text: problem, isWarning: true)
                }
                // The mailbox's own notes, like a draft that didn't save, sit under this sheet otherwise.
                if let notice = composer.model.notice {
                    MailStrip(systemImage: "info.circle", text: notice)
                }
                addressCard

                // Mail leaves Totality, so a mention goes in as plain words: a person's name, a doc's title,
                // a date. No links or Totality IDs are ever in a mail.
                if focus == .body, let typed = MentionText.typing(composer.draft.body) {
                    MentionPicker(query: typed) { mention in
                        Task {
                            var words = mention.shown
                            if case .person(let handle) = mention {
                                words = await mentionSource?.name(handle) ?? "@\(handle)"
                            }
                            composer.draft.body = MentionText.replacingTyped(in: composer.draft.body, with: words)
                        }
                    }
                }

                #if os(iOS)
                MailBodyEditor(text: $composer.draft.body, height: Self.bodyHeight, focus: $focus, editor: editor, preview: $preview)
                #else
                WritingBox("Message", text: $composer.draft.body, height: Self.bodyHeight, isRaised: false)
                    .focused($focus, equals: .body)
                    .overlay(alignment: .topLeading) {
                        if composer.draft.body.isEmpty {
                            Text("Write your message")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textTertiary.color)
                                .padding(.leading, Space.s1)
                                .padding(.top, Space.s2)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                PlainEditorBar(text: $composer.draft.body, mentions: true)
                #endif

                ForEach(composer.draft.attachments) { file in
                    attachmentRow(file)
                }
                if composer.isAttaching {
                    HStack(spacing: Space.s2) {
                        ProgressView()
                        Text(composer.loadingFiles.count == 1 ? "Attaching \(composer.loadingFiles[0])" : "Attaching \(composer.loadingFiles.count) files")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(minHeight: Metric.headerButton)
                }
                #if !os(iOS)
                draftTools
                #endif

                if let note = composer.routeNote, let summary = composer.routeSummary {
                    Button { showingRoute.toggle() } label: {
                        let line = showingRoute ? note.text : summary
                        Label(includesCalendarDetails ? "\(line) Calendar guests aren’t changed." : line,
                              systemImage: note.isSealed ? "lock" : "eye")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Space.s2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows how this message travels")
                } else if includesCalendarDetails {
                    Label(calendarRoutePreview, systemImage: "info.circle")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, Space.s2)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.field))
                }
            }
            .padding(Space.s4)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if composer.draft.to.isEmpty { focus = .field(.to) }
            #if os(iOS)
            if !composer.draft.to.isEmpty && composer.draft.origin == nil && !composer.draft.body.isEmpty {
                preview = true
            }
            #endif
        }
    }

    // MARK: Addresses

    private var addressCard: some View {
        let theme = Theme.current
        return GlassGroup {
            addressLine(.to)
            if composer.showsCopies {
                rowRule
                addressLine(.cc)
                rowRule
                addressLine(.bcc)
            }
            rowRule
            fromLine
            rowRule
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                fieldLabel("Subject")
                TextField(
                    "Subject", text: $composer.draft.subject,
                    prompt: Text("Add a subject").foregroundStyle(theme.textTertiary.color)
                )
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .subject)
            }
            .frame(minHeight: Metric.headerButton)
        }
    }

    private var rowRule: some View {
        Rectangle()
            .fill(Theme.current.highlight.color)
            .frame(height: Space.hairline)
            .accessibilityHidden(true)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(Typeface.homeMusicArtist)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(width: labelWidth, alignment: .leading)
    }

    private var fromLine: some View {
        let theme = Theme.current
        return HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            fieldLabel("From")
            if composer.senders.isEmpty {
                fromAddress
            } else {
                Menu {
                    Button(composer.model.mailbox.address) { composer.send(from: nil) }
                    ForEach(composer.senders, id: \.self) { account in
                        Button(account.address) { composer.send(from: account) }
                    }
                } label: {
                    HStack(spacing: Space.s1) {
                        fromAddress
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .accessibilityLabel("From \(composer.fromAddress)")
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: Metric.headerButton)
    }

    private var fromAddress: some View {
        Text(composer.fromAddress.isEmpty ? "No sending address" : composer.sender == nil && !composer.senders.isEmpty
             ? MailAddress(address: composer.fromAddress).domain : composer.fromAddress)
            .accessibilityLabel(composer.fromAddress)
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func addressLine(_ field: MailField) -> some View {
        let theme = Theme.current
        let suggestions = focus == .field(field) ? Array(composer.suggestions(for: field).prefix(Self.mostSuggestions)) : []
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.s2))
        return VStack(alignment: .leading, spacing: Space.s2) {
            layout {
                fieldLabel(field.label)
                MailChipFlow(spacing: Space.s2) {
                    ForEach(composer.addresses(field), id: \.self) { address in
                        MailAddressChip(address: address) { composer.remove(address, from: field) }
                    }
                    TextField(
                        field.label, text: typed(field),
                        prompt: Text(composer.addresses(field).isEmpty ? "Name or address" : "")
                            .foregroundStyle(theme.textTertiary.color)
                    )
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        #endif
                        .focused($focus, equals: .field(field))
                        .onSubmit { composer.commit(field) }
                        .frame(minWidth: Space.s8)
                        .accessibilityLabel(field.label)
                }
                if field == .to, !composer.showsCopies, composer.draft.to.isEmpty || focus == .field(.to) {
                    Button("Cc/Bcc") { composer.showsCopies = true }
                        .font(Typeface.caption)
                        .foregroundStyle(theme.accent.color)
                        .buttonStyle(TextPress())
                }
            }
            .padding(.vertical, Space.s1)
            .frame(minHeight: Metric.headerButton)
            ForEach(suggestions, id: \.self) { person in
                Button {
                    composer.choose(person, for: field)
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(person.displayName)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                        if !person.name.isEmpty {
                            Text(person.address)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .padding(.vertical, Space.s1)
                    .padding(.leading, labelWidth + Space.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("From people in your mail on this device")
            }
        }
        .onChange(of: focus) { old, _ in
            if old == .field(field) { composer.commit(field) }
        }
    }

    private func typed(_ field: MailField) -> Binding<String> {
        Binding {
            composer.typed[field] ?? ""
        } set: { text in
            composer.typed[field] = text
            composer.typing(in: field)
        }
    }

    // MARK: Files

    private func attachmentRow(_ file: MailDraftAttachment) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: file.mimeType.hasPrefix("image/") ? "photo" : "doc")
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(file.name)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Text(Int64(file.data.count).formatted(.byteCount(style: .file)))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Button {
                composer.removeAttachment(file.id)
            } label: {
                Image(systemName: "xmark.circle")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
                    .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(file.name)")
        }
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    @ViewBuilder private var draftTools: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.s2) {
                fileAndPhotoTools
                discardTool
                if composer.model.readerAttachments != nil { readerTool }
            }
        } else if composer.model.readerAttachments != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { attachmentTools }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s2) {
                        fileAndPhotoTools
                        discardTool
                    }
                    readerTool
                }
            }
        } else {
            HStack(spacing: Space.s2) { attachmentTools }
        }
    }

    @ViewBuilder private var attachmentTools: some View {
        fileAndPhotoTools
        if composer.model.readerAttachments != nil { readerTool }
        discardTool
    }

    @ViewBuilder private var fileAndPhotoTools: some View {
        TileButton(AttachSource.photos.title, systemImage: AttachSource.photos.systemImage) { choosingPhotos = true }
        TileButton(AttachSource.files.title, systemImage: AttachSource.files.systemImage) { importing = true }
    }

    private var readerTool: some View {
        TileButton(AttachSource.reader.title, systemImage: AttachSource.reader.systemImage) { choosingReader = true }
    }

    private var discardTool: some View {
        HeaderButton("Discard", systemImage: "trash") { confirmingDiscard = true }
    }

    private func attach(_ urls: [URL]) {
        for url in urls {
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            // Off the main thread: a file can be large, or still coming down from iCloud.
            Task {
                await composer.attach(name: url.lastPathComponent, mimeType: mime) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }
            }
        }
    }

    /// Attaches what the shared chooser handed back. Mail only ever sees the bytes.
    private func attach(_ media: [ChosenMedia]) {
        for one in media {
            switch one {
            case .photo(let data, let type):
                let kind = type.flatMap { UTType($0) } ?? .jpeg
                let name = "Photo \(composer.draft.attachments.count + 1).\(kind.preferredFilenameExtension ?? "jpg")"
                composer.attach(name: name, mimeType: kind.preferredMIMEType ?? "application/octet-stream", data: data)
            case .video(let url):
                defer { try? FileManager.default.removeItem(at: url) }
                guard let data = try? Data(contentsOf: url) else {
                    composer.problem = "A video couldn't be read, so it wasn't attached."
                    continue
                }
                let kind = UTType(filenameExtension: url.pathExtension) ?? .movie
                let name = "Video \(composer.draft.attachments.count + 1).\(kind.preferredFilenameExtension ?? "mov")"
                composer.attach(name: name, mimeType: kind.preferredMIMEType ?? "video/quicktime", data: data)
            }
        }
    }

    #if os(iOS)
    private var formatBar: some View {
        MailFormatBar(editor: editor, preview: $preview) {
            Menu {
                Text(composer.draftStatus)
                Button(AttachSource.photos.title, systemImage: AttachSource.photos.systemImage) { choosingPhotos = true }
                Button(AttachSource.files.title, systemImage: AttachSource.files.systemImage) { importing = true }
                if composer.model.readerAttachments != nil {
                    Button(AttachSource.reader.title, systemImage: AttachSource.reader.systemImage) { choosingReader = true }
                }
                if !composer.showsCopies {
                    Button("Cc/Bcc") { composer.showsCopies = true }
                }
                Button("Mention", systemImage: "at") {
                    preview = false
                    editor.view?.becomeFirstResponder()
                    editor.view?.insertText("@")
                }
                Button("Undo", systemImage: "arrow.uturn.backward") {
                    preview = false
                    editor.view?.undoManager?.undo()
                }
                Divider()
                Button("Discard draft", systemImage: "trash", role: .destructive) { confirmingDiscard = true }
            } label: {
                Image(systemName: "plus").font(Typeface.body)
                    .frame(maxWidth: .infinity, minHeight: Space.s7)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Attachments and draft options")
        }
    }
    #endif

    // MARK: Sending

    @ViewBuilder private var sendingBar: some View {
        let theme = Theme.current
        switch composer.phase {
        case .writing:
            VStack(spacing: Space.s2) {
                #if os(iOS)
                formatBar
                #endif
                HeaderPill("Send", systemImage: "paperplane", isProminent: true, expands: true) {
                    Task { await composer.pressSend() }
                }
                .disabled(!composer.canSend)
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s2)
        case .holding(let until):
            UndoBar("Sending", until: until) { composer.undoSend() }
            .padding(Space.s4)
            .transition(Motion.isReduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        case .sending:
            HStack(spacing: Space.s3) {
                ProgressView()
                Text("Sending")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            .neumorphic(.raised, in: Capsule())
            .padding(Space.s4)
        default:
            EmptyView()
        }
    }
}

/// Someone on a message being written. One that isn't an address yet shows in the warning colour.
struct MailAddressChip: View {
    let address: MailAddress
    let onRemove: () -> Void

    var body: some View {
        let isWrong = !address.isWellFormed
        GlassChip(address.displayName, isWarning: isWrong, onRemove: onRemove)
            .accessibilityElement(children: .contain)
            .accessibilityValue(isWrong ? "Not an email address" : address.address)
    }
}

/// Chips left to right, wrapping onto new lines, with the text field taking what's left of the last.
struct MailChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    proposal: ProposedViewSize(width: item.width, height: row.height)
                )
            }
        }
    }

    private struct Item {
        let index: Int
        let x: CGFloat
        let width: CGFloat
    }

    private struct Row {
        var y: CGFloat
        var height: CGFloat = 0
        var width: CGFloat = 0
        var items: [Item] = []
    }

    /// The last subview is the text field, which stretches to the end of its row.
    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row(y: 0)]
        for (index, subview) in subviews.enumerated() {
            let isLast = index == subviews.count - 1
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            var row = rows[rows.count - 1]
            let x = row.items.isEmpty ? 0 : row.width + spacing
            if !row.items.isEmpty, x + size.width > width {
                let y = row.y + row.height + spacing
                rows.append(Row(y: y))
                row = rows[rows.count - 1]
            }
            let start = row.items.isEmpty ? 0 : row.width + spacing
            let itemWidth = isLast && width.isFinite ? max(size.width, width - start) : size.width
            row.items.append(Item(index: index, x: start, width: itemWidth))
            row.width = start + itemWidth
            row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

/// How a send went, said plainly for each person. Whoever it didn't reach is still on the draft.
struct MailSendOutcomeView: View {
    let result: MailSendResult
    let onKeepWriting: () -> Void

    private var title: String {
        if result.recipients.contains(where: { $0.outcome == .mayHaveSent }) { return "No reply yet" }
        if result.deliveredToEveryone { return "Sent" }
        return result.sent == nil ? "Not sent" : "Sent to some of them"
    }

    private var summary: String {
        if result.recipients.contains(where: { $0.outcome == .mayHaveSent }) {
            return "Delivery couldn’t be confirmed. Sending again could send it twice."
        }
        if result.deliveredToEveryone {
            return result.recipients.allSatisfy { $0.outcome == .delivered }
                ? "Everyone it was for has it." : "Outside mail services haven’t confirmed delivery."
        }
        if result.sent == nil { return "Nobody got it. It's still a draft with everything you wrote, so you can fix it and send it again." }
        return "The people it didn't reach are still on a draft, with everything you wrote."
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                Label(title, systemImage: result.deliveredToEveryone ? "paperplane" : "exclamationmark.triangle")
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                Text(summary)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                VStack(alignment: .leading, spacing: Space.s3) {
                    ForEach(Array(result.recipients.enumerated()), id: \.offset) { _, recipient in
                        row(recipient)
                    }
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg))
                if result.sent != nil, !result.keptCopy {
                    MailStrip(systemImage: "iphone", text: MailWording.copyOnDevice)
                }
                if result.sent != nil, result.recipients.allSatisfy({ $0.outcome == .delivered }) {
                    Label(MailWording.betweenAccounts, systemImage: "lock")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if result.remaining != nil {
                    Button("Back to the draft", systemImage: "square.and.pencil", action: onKeepWriting)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.accent.color)
                        .buttonStyle(TextPress())
                        .padding(.top, Space.s2)
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ recipient: MailSendResult.Recipient) -> some View {
        let theme = Theme.current
        let delivered = recipient.outcome == .delivered || recipient.outcome == .sentOutside
        return HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
            Image(systemName: delivered ? "checkmark.circle" : "exclamationmark.circle")
                .font(Typeface.body)
                .foregroundStyle(delivered ? theme.success.color : theme.danger.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(recipient.address.displayName)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                if !recipient.address.name.isEmpty {
                    Text(recipient.address.address)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Text(MailWording.outcome(recipient.outcome))
                    .font(Typeface.caption)
                    .foregroundStyle(delivered ? theme.textSecondary.color : theme.danger.color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A Calendar handoff into the ordinary editable composer on the current mailbox.
public struct EventMailComposeSheet: View {
    private let draft: EventEmailDraft
    private let model: MailModel
    private let onClose: () -> Void
    @State private var composer: MailComposer?

    public init(draft: EventEmailDraft, model: MailModel, onClose: @escaping () -> Void) {
        self.draft = draft
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        Group {
            if let composer {
                MailComposeView(composer: composer, includesCalendarDetails: true, onClose: onClose)
            } else {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HeaderButton("Back", systemImage: "chevron.left", action: onClose)
                    if case .loading = model.phase {
                        ProgressView("Opening Mail…")
                    } else {
                        Text("Mail couldn’t open. Unlock your mailbox or try again.").font(Typeface.callout)
                        HeaderPill("Try again") { Task { await model.refresh() } }
                    }
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Backdrop())
            }
        }
        .task {
            if case .loading = model.phase { await model.refresh() }
            prepare()
        }
        .onChange(of: model.phase) { prepare() }
    }

    private func prepare() {
        guard !Task.isCancelled, composer == nil, model.phase == .ready else { return }
        composer = MailComposer.eventDetails(draft, in: model)
    }
}
