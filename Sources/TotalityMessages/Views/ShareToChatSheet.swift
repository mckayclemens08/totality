import SwiftUI
import TotalityCore
import TotalityUI

/// Send something from another module to chats, as on the approved share-to-chat canvas (2026-11-26): people, groups
/// and channels you can post to in one grid, pick up to ten, add a note, send. It goes as an end-to-end encrypted
/// message holding only the item's ID.
@MainActor
public struct ShareToChatSheet: View {
    let model: MessagesModel
    let request: ShareRequest
    let canDeliver: @MainActor () -> Bool
    let onDone: () -> Void
    let onDraft: (@MainActor (String) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var selected: [String] = []
    @State private var note = ""
    @State private var postable: Set<String> = []
    @State private var sending = false
    @State private var failures: [String: String] = [:]
    @State private var copied = false
    @State private var delivery: ShareDelivery
    @State private var sendTask: Task<Void, Never>?
    @State private var blockedRetries: Set<String> = []

    public init(model: MessagesModel, request: ShareRequest, owner: String, canDeliver: @escaping @MainActor () -> Bool,
                onDraft: (@MainActor (String) -> Void)? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.request = request
        self.canDeliver = canDeliver
        self.onDone = onDone
        self.onDraft = onDraft
        _delivery = State(initialValue: ShareDelivery(request: request, owner: owner))
    }

    public var body: some View {
        if canDeliver() { contents }
    }

    private var contents: some View {
        let theme = Theme.current
        return NavigationStack {
            choices
                .sheetHeader(onDraft == nil ? "Send to" : "Choose a chat", close: "Cancel", onClose: onDone) {
                    if !selected.isEmpty {
                        Text("\(selected.count) selected").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
        }
        .task {
            guard canDeliver() else { return }
            await model.connect()
            guard !Task.isCancelled, canDeliver() else { return }
            postable = await model.postableChannels()
        }
        .onChange(of: model.shareTargets.map(\.id)) { _, offered in
            // A chat that is no longer offered can't stay chosen out of sight.
            guard !sending else { return }
            selected.removeAll { !offered.contains($0) }
            failures = failures.filter { offered.contains($0.key) }
        }
        .onChange(of: selected) { _, ids in
            delivery.people = model.people(in: ids).merging(delivery.people.filter { ids.contains($0.key) || delivery.progress[$0.key] != nil }) { _, picked in picked }
        }
        .onDisappear { sendTask?.cancel() }
    }

    private var choices: some View {
        let theme = Theme.current
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                SearchBox("Search chats and people", text: $query)
                if targets.isEmpty {
                    Text(query.isEmpty ? "You have no chats yet. Start one in Messages first." : "No chats match.")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity).padding(.vertical, Space.s4)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s2, alignment: .top), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: Space.s3) {
                        ForEach(targets) { chat in cell(chat) }
                    }
                }
                if let disclosure = request.disclosure {
                    reviewedPreview(disclosure)
                } else {
                    preview
                }
                if onDraft == nil {
                    TextField("Add a note (optional)", text: $note, prompt: .prompt("Add a note (optional)"), axis: .vertical)
                        .lineLimit(1...3)
                        .raisedField()
                        .disabled(sending)
                }
                if onDraft == nil, selected.count >= ShareLimits.maxTargets {
                    Text("You can send to \(ShareLimits.maxTargets) chats at a time.")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                ForEach(failures.sorted(by: { $0.key < $1.key }), id: \.key) { id, reason in
                    Text("\(name(of: id)) · \(reason)")
                        .font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
                HeaderPill(sendLabel, systemImage: onDraft == nil ? "paperplane" : "square.and.pencil", isProminent: true, expands: true, action: send)
                    .opacity(sending ? 0 : 1)
                    .overlay { if sending { ProgressView() } }
                    .disabled(!canSend)
                if onDraft == nil { links }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
    }

    // MARK: Parts

    private func reviewedPreview(_ disclosure: String) -> some View {
        let theme = Theme.current
        let label = if onDraft != nil { "Draft" }
            else if let id = selected.first, selected.count == 1 { "What \(name(of: id)) receives" }
            else { "What recipients receive" }
        let sentNote = ShareRequest.sentNote(note)
        let title = request.ref.preview.title
        let remainder = request.text.flatMap { text -> String? in
            if text == title { return nil }
            return !title.isEmpty && text.hasPrefix(title + "\n") ? String(text.dropFirst(title.count + 1)) : text
        }
        return VStack(alignment: .leading, spacing: Space.s1) {
            SectionLabel(label)
            if !title.isEmpty {
                Text(title).font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let remainder {
                Text(remainder).font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !sentNote.isEmpty {
                Text("Note included: “\(sentNote)”")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(disclosure).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
    }

    private var preview: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            // A face only when a person wrote it; a workout's name isn't someone's.
            if !request.author.isEmpty {
                PersonFace(photo: nil, name: request.authorName, diameter: Space.s6 + Space.s2)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(request.authorName).font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.textPrimary.color).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(request.snippet.isEmpty ? "Post" : request.snippet).font(Typeface.micro).foregroundStyle(theme.textSecondary.color).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(request.author.isEmpty ? "Sending \(request.authorName)" : "Sending a post by \(request.authorName)")
    }

    @ViewBuilder private var links: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            if let link = request.link {
                HStack(spacing: Space.s2) {
                    HeaderPill(copied ? "Copied" : "Copy link", systemImage: "link", expands: true) { copyLink() }
                    SharePill("More", item: link, expands: true)
                }
            }
            if let reason = request.linkReason {
                Text(reason).font(Typeface.micro).foregroundStyle(theme.textSecondary.color).multilineTextAlignment(.center)
            }
        }
    }

    private func cell(_ chat: ChatSummary) -> some View {
        let theme = Theme.current
        let isOn = selected.contains(chat.id)
        let title = name(of: chat)
        return Button { toggle(chat.id) } label: {
            VStack(spacing: Space.s1) {
                ZStack(alignment: .topTrailing) {
                    avatar(chat, title: title)
                        .overlay { if isOn { Circle().stroke(theme.accent.color, lineWidth: 3) } }
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(Typeface.micro.weight(.bold))
                            .foregroundStyle(theme.accentOn.color)
                            .fixedIcon()
                            .frame(width: Space.s5 - Space.s1, height: Space.s5 - Space.s1)
                            .background(Circle().fill(theme.accent.color))
                            .offset(x: Space.s1, y: -Space.s1)
                    }
                }
                Text(title)
                    .font(isOn ? Typeface.micro.weight(.bold) : Typeface.micro)
                    .foregroundStyle(isOn ? theme.accent.color : theme.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .disabled(sending || blockedRetries.contains(chat.id))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private func avatar(_ chat: ChatSummary, title: String) -> some View {
        let theme = Theme.current
        if let person = chat.otherPerson {
            PersonFace(photo: model.people.profile(ofMatrixID: person)?.photo, name: title)
        } else if chat.isChannel {
            Image(systemName: "megaphone.fill")
                .foregroundStyle(theme.accent.color)
                .font(Typeface.body).fixedIcon()
                .frame(width: Space.s7, height: Space.s7)
                .neumorphic(.raised, in: Circle())
        } else {
            GroupAvatar(title: chat.title, location: chat.photo, messages: model)
        }
    }

    // MARK: Logic

    private var targets: [ChatSummary] {
        model.shareTargets
            .filter { !$0.isChannel || postable.contains($0.id) }
            .filter { query.isEmpty || name(of: $0).localizedCaseInsensitiveContains(query) }
    }

    private func name(of chat: ChatSummary) -> String {
        chat.otherPerson.flatMap { model.people.profile(ofMatrixID: $0)?.name } ?? chat.title
    }

    private func name(of id: String) -> String {
        model.chats.first { $0.id == id }.map(name(of:)) ?? "A chat"
    }

    private var canSend: Bool {
        !sending && ShareLimits.canSend(selected: selected.count)
    }

    private var sendLabel: String {
        if onDraft != nil { return "Open draft" }
        return selected.isEmpty ? "Choose who to send to" : failures.isEmpty ? "Send to \(selected.count)" : "Try again"
    }

    private func toggle(_ id: String) {
        if let index = selected.firstIndex(of: id) {
            selected.remove(at: index)
        } else if onDraft != nil {
            selected = [id]
        } else if selected.count < ShareLimits.maxTargets {
            selected.append(id)
        }
        failures[id] = nil
    }

    private func send() {
        guard canSend, canDeliver() else { return }
        if let onDraft, let chat = selected.first {
            onDraft(chat)
            return
        }
        sending = true
        let chats = selected
        let note = note
        sendTask = Task {
            let result = await model.share(delivery, note: note, to: chats, canDeliver: canDeliver)
            guard !Task.isCancelled, canDeliver() else { return }
            sendTask = nil
            sending = false
            for (id, reason) in result.failed { failures[id] = reason }
            for id in result.sent { failures[id] = nil }
            for (id, part) in delivery.progress {
                if part == .complete || part == .unconfirmedItem || part == .unconfirmedNote {
                    blockedRetries.insert(id)
                }
            }
            let offered = model.shareTargets.map(\.id)
            selected.removeAll { blockedRetries.contains($0) || !offered.contains($0) }
            if failures.isEmpty { onDone() }
        }
    }

    private func copyLink() {
        guard let link = request.link else { return }
        copied = Clipboard.copy(link.absoluteString)
    }
}
