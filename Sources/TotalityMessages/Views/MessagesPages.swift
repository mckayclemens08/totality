import SwiftUI
import TotalityCore
import TotalityUI

/// Everyone asking to message you, each with Accept, Delete and Block.
struct MessageRequestsView: View {
    let model: MessagesModel
    /// The one an alert opened, scrolled to and outlined.
    var highlighted: String?

    var body: some View {
        let theme = Theme.current
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Metric.tileGap) {
                    if let notice = model.notice { Banner(text: notice) }
                    ForEach(model.messageRequests) { request in
                        RequestCard(name: "@\(request.username)", detail: request.preview ?? "Wants to message you",
                                    face: .person(model.people.shownName(of: request.username), model.people.photo(of: request.username)),
                                    isHighlighted: highlighted == request.id || highlighted == request.username,
                                    onAccept: { await model.accept(request) }, onDelete: { await model.decline(request) },
                                    onBlock: { await model.block(request) })
                            .id(request.id)
                    }
                    ForEach(model.requests) { request in
                        RequestCard(name: request.isGroup ? request.title : "@\(request.title)",
                                    detail: request.isChannel ? "Invited you to follow a broadcast channel"
                                        : request.isGroup ? model.invitationLine(request) : request.lastMessage ?? "Wants to message you",
                                    face: request.isChannel ? .channel : request.isGroup ? .group : .person(request.title, model.people.photo(of: request.title)),
                                    blocks: request.isGroup ? request.from.map(MessagesUsername.display) : nil,
                                    isHighlighted: highlighted == request.id,
                                    onAccept: { await model.accept(request) }, onDelete: { await model.decline(request) },
                                    onBlock: { await model.block(request) })
                            .id(request.id)
                    }
                    if model.messageRequests.isEmpty && model.requests.isEmpty {
                        EmptyCard("No message requests", systemImage: "person")
                    } else {
                        Text("They can’t see you’ve read it until you accept.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(Space.s4)
            }
            .onChange(of: highlighted, initial: true) { _, target in
                guard let target else { return }
                let row = model.messageRequests.first { $0.id == target || $0.username == target }?.id ?? target
                withMotion(Motion.smooth) { proxy.scrollTo(row, anchor: .center) }
                model.requestedRequestID = nil
            }
        }
        .background(Backdrop())
        .pushedHeader("Message requests")
        .motion(Motion.snappy, value: model.requests)
        .motion(Motion.snappy, value: model.messageRequests)
    }
}

private struct RequestCard: View {
    enum Face: Equatable {
        case person(String, Data?), group, channel
    }

    let name: String
    let detail: String
    let face: Face
    /// Who Block blocks, when it isn't the name on the card.
    var blocks: String?
    let isHighlighted: Bool
    let onAccept: () async -> Void
    let onDelete: () async -> Void
    let onBlock: () async -> Void
    @State private var confirmingBlock = false
    @State private var working = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let blocked = blocks.map { "@\($0)" } ?? name
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                switch face {
                case .person(let person, let photo): PersonFace(photo: photo, name: person)
                case .group: TileIconSquare("person.2", color: theme.plum.color)
                case .channel: TileIconSquare("speaker.wave.2", color: theme.gold.color)
                }
                VStack(alignment: .leading, spacing: Space.hairline + Space.hairline) {
                    Text(name).font(Typeface.tileRow.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                    Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .accessibilityElement(children: .combine)
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s2))
            row {
                HeaderPill("Accept", isProminent: true, expands: true) { run(onAccept) }
                HeaderPill("Delete", expands: true) { run(onDelete) }
                HeaderPill("Block", expands: true, isDestructive: true) { confirmingBlock = true }
            }
            .disabled(working)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                    .strokeBorder(theme.accent.color, lineWidth: Metric.selectionOutline)
            }
        }
        .confirmationDialog("Block \(blocked)?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { run(onBlock) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their request is deleted, and nothing from them reaches you in Social, Messages or Mail. They aren't told.")
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        guard !working else { return }
        working = true
        Task {
            await action()
            working = false
        }
    }
}

/// Finds chats by name and messages by the words in them, on this iPhone.
struct MessageSearchView: View {
    let model: MessagesModel
    /// Set to look only through one chat's messages.
    var room: String? = nil
    let onOpen: (String) -> Void
    @State private var query: String
    @State private var depth = 1
    @State private var again = 0
    @State private var words = MessageWordSearch()
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: MessagesModel, query: String = "", room: String? = nil, onOpen: @escaping (String) -> Void) {
        self.model = model
        self.room = room
        self.onOpen = onOpen
        _query = State(initialValue: query)
    }

    private var asked: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var request: MessageWordSearch.Request {
        .init(words: query, depth: depth, again: again, chats: asked.isEmpty ? [] : model.searchedChats)
    }

    var body: some View {
        let chats = asked.isEmpty || room != nil ? [] : model.filtered(query)
        let found = room.map { only in words.results.filter { $0.roomID == only } } ?? words.results
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                SearchBox("Search", text: $query).focused($typing)
                if !chats.isEmpty {
                    SectionLabel("Chats", sentenceCase: true)
                    GlassGroup {
                        ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
                            if index > 0 { RowLine() }
                            ChatRow(chat: chat, messages: model, inCard: true, onOpen: { onOpen(chat.id) })
                        }
                    }
                }
                if !found.isEmpty {
                    SectionLabel("Messages", sentenceCase: true)
                    GlassGroup {
                        ForEach(Array(found.enumerated()), id: \.element.id) { index, hit in
                            if index > 0 { RowLine() }
                            row(hit)
                        }
                    }
                }
                if !asked.isEmpty { ending(foundChats: !chats.isEmpty) }
            }
            .padding(Space.s4)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Backdrop())
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("Search").font(Typeface.headline).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .overlay(alignment: .leading) {
                    HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
                }
                .padding(.horizontal, Space.s4).headerTop()
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .onChange(of: query) { depth = 1 }
        .task(id: request) { await words.run(request, in: model) }
        .onAppear { if query.isEmpty { typing = true } }
    }

    private func row(_ hit: MessageSearchResult) -> some View {
        let theme = Theme.current
        let chat = model.searchFace(for: hit)
        return Button {
            if let room = model.openSearchHit(hit) {
                onOpen(room)
            } else {
                words.remove(hit)
                again += 1
            }
        } label: {
            HStack(spacing: Space.s3) {
                ChatFace(chat: chat, title: hit.roomTitle, messages: model)
                VStack(alignment: .leading, spacing: Space.hairline + Space.hairline) {
                    Text(hit.roomTitle).font(Typeface.tileRow.weight(.semibold)).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                    line(hit, inGroup: chat?.isGroup == true || model.managedChats[hit.roomID] != nil)
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(MessagesTime.result(hit.timestamp, now: model.searchDate)).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    /// What was written, with the words looked for marked. Whoever wrote it is named where it could be anyone.
    private func line(_ hit: MessageSearchResult, inGroup: Bool) -> Text {
        let who = hit.senderName == model.userID || inGroup ? "\(model.senderName(of: hit)): " : ""
        var marked = AttributedString(who + hit.snippet)
        for word in asked.split(whereSeparator: \.isWhitespace) {
            var from = marked.startIndex
            while let found = marked[from...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                marked[found].backgroundColor = Theme.current.highlightYellow.color
                from = found.upperBound
            }
        }
        return Text(marked)
    }

    @ViewBuilder private func ending(foundChats: Bool) -> some View {
        let theme = Theme.current
        if words.searching && words.results.isEmpty {
            ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Searching messages")
        } else if words.failed {
            HeaderPill("Try searching again", systemImage: "arrow.clockwise", expands: true) { again += 1 }
        } else {
            if words.results.isEmpty && !foundChats { EmptyCard(MessageSearchCopy.noMatches, systemImage: "magnifyingglass") }
            if words.hasMore { HeaderPill("More results", expands: true) { depth += 1 } }
            Text(model.searchCoverage)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Who can message you, receipts, disappearing messages, blocked people and the backup, on one sheet.
struct MessageSettingsView: View {
    let model: MessagesModel
    let onBlocked: () -> Void
    let onBackup: () -> Void
    let onDone: () -> Void
    @State private var blocked: Int?

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                SectionLabel("Who can message you", sentenceCase: true)
                GlassGroup {
                    ForEach(MessageReach.allCases) { choice in
                        if choice != MessageReach.allCases.first { RowLine() }
                        ChoiceMarkRow(choice.title, isOn: model.reach == choice) {
                            Haptics.play(.toggle)
                            Task { await model.setReach(choice) }
                        }
                    }
                }
                .disabled(model.reach == nil)
                if let notice = model.notice {
                    Text(notice).font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
                // Each person's own, so there's nothing to change until they're connected.
                if model.userID != nil {
                    GlassGroup {
                        SwitchRow("Read receipts", detail: "Off for you also hides theirs", isOn: Binding(
                            get: { model.shareReadAndTyping }, set: { model.setShareReadAndTyping($0) }
                        ))
                        RowLine()
                        SwitchRow("Typing", isOn: Binding(get: { model.shareTyping }, set: { model.setShareTyping($0) }))
                    }
                }
                GlassGroup {
                    if model.blockList != nil {
                        Button(action: onBlocked) { SettingsRow("Blocked", value: blocked.map(String.init)) }
                            .buttonStyle(SoftPress())
                    }
                    if model.userID != nil {
                        if model.blockList != nil { RowLine() }
                        Menu {
                            Picker("Default for disappearing messages", selection: Binding(
                                get: { model.newChatsDisappear }, set: { model.setNewChatsDisappear($0) }
                            )) {
                                ForEach(Disappearing.allCases) { Text($0.label).tag($0) }
                            }
                        } label: {
                            SettingsRow("Default for disappearing messages", value: model.newChatsDisappear.label, hasChevron: false)
                        }
                    }
                }
                backup
            }
            .padding(Space.s4)
        }
        .sheetHeader("Message settings", onClose: onDone)
        .task { await model.loadPrivacy() }
        .task { blocked = try? await model.blockList?.names().count }
    }

    private var backup: some View {
        let theme = Theme.current
        let (detail, state, needsYou): (String, String, Bool) = switch model.keys {
        case .checking: ("Checking", "", false)
        case .backedUp: ("On, opened by your recovery key", "Up to date", false)
        case .needsRecoveryKey, .canRestore: ("Needs your recovery key", "Add key", true)
        case .doesntOpen: ("New messages aren’t being saved for a new phone", "Fix", true)
        case .failed: ("Couldn’t check the backup", "Try again", true)
        }
        let row = HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text("Message backup").font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Text(state).font(Typeface.caption).foregroundStyle(needsYou ? theme.danger.color : theme.success.color)
        }
        .padding(.vertical, Space.s1)
        .frame(minHeight: Space.s7)
        .contentShape(Rectangle())
        return GlassGroup {
            if needsYou {
                Button(action: onBackup) { row }.buttonStyle(SoftPress())
            } else {
                row.accessibilityElement(children: .combine)
            }
        }
    }
}

extension MessagesModel {
    func invitationLine(_ request: ChatSummary) -> String {
        guard let sender = request.from else { return "Added you to a group chat" }
        let name = people.name(ofMatrixID: sender).split(separator: " ").first.map(String.init) ?? MessagesUsername.display(sender)
        return "\(name) added you to a group chat"
    }

    func searchFace(for hit: MessageSearchResult) -> ChatSummary? {
        #if DEBUG
        if skipsAutomaticLoad && hit.roomID == "sample-gear" { return nil }
        #endif
        return managedChats[hit.roomID] == nil ? chats.first { $0.id == hit.roomID } : nil
    }

    var searchDate: Date {
        #if DEBUG
        if skipsAutomaticLoad { return DebugSampleAssets.homeDate }
        #endif
        return Date()
    }

    var searchCoverage: String { MessageSearchCopy.coverage(now: searchDate) }
}
