import SwiftUI
import TotalityCore
import TotalityUI

/// Messages' first screen: requests, then conversations newest first, a search box, and New message.
/// Nothing else competes for space.
public struct MessagesHomeView: View {
    /// Room under the last chat. The bar's own height is already the list's safe-area inset.
    static let listEndMargin = Space.s6

    @Environment(\.isOffline) private var isOffline
    @Bindable private var model: MessagesModel
    private let onClose: (() -> Void)?

    @State private var opened: String?
    #if DEBUG
    @State private var sharingContactPicture = false
    @State private var pictureLaunch = MessagePicture.Launch()
    private var shareSample: ((@escaping () -> Void) -> AnyView)?

    public func sampleContactSheet(_ make: @escaping (@escaping () -> Void) -> AnyView) -> Self {
        var copy = self
        copy.shareSample = make
        return copy
    }
    #endif
    @State private var showingQueue = false
    @State private var composing = false
    @State private var searching = false
    @State private var searchStart = ""
    private var mutedChats: Set<String> { model.mutedChats }
    @State private var pinnedChats: Set<String> = []
    @State private var archivedChats: Set<String> = []
    @Environment(\.chatPlacementDefaults) private var placementDefaults
    @State private var showingArchived = false
    @State private var showingRequests = false
    @State private var showingCamera = false
    /// Capture destination chat IDs when starting from a row or menu, and pending compose media.
    @State private var pendingCameraRecipients: [String] = []
    /// Who they were when the camera opened.
    @State private var pendingCameraPeople: [String: String] = [:]
    /// The media with who it's for, so the sheet can't open holding an older choice.
    @State private var capture: OnceCapture?
    @State private var showingOnceLibrary = false
    @State private var makingGroup = false
    @State private var makingChannel = false
    @State private var showingBlocked = false
    @State private var fixingBackup = false
    @State private var showingSettings = false
    @State private var highlightedRequestID: String?

    private let onOpenAccount: (() -> Void)?

    public init(model: MessagesModel, onClose: (() -> Void)? = nil, onOpenAccount: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
        self.onOpenAccount = onOpenAccount
    }

    /// Opens a chat the home tile or search asked for.
    private func openRequested() {
        guard let chat = model.requestedChat else { return }
        model.requestedChat = nil
        opened = chat
    }

    public var body: some View {
        let theme = Theme.current
        #if DEBUG && os(iOS)
        let sampleLibrary = model.skipsAutomaticLoad && DebugSampleAssets.isSample ? SampleChatPhotos.shared : nil
        #endif
        NavigationStack {
            // The header sits above the content, not over it, so one backdrop runs behind both without a seam (2026-12-02).
            VStack(spacing: 0) {
                header
                content
            }
                .background(Backdrop())
                .edgeSwipeBack(onClose, closesModule: true)
                .clearsBottomBar()
                .navigationTitle("Messages")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
                // Messages draws its own header (redesign, 2026-11-17).
                .toolbar(.hidden, for: .navigationBar)
                #endif
                .navigationDestination(isPresented: $showingQueue) {
                    MessageOutbox(outbox: .shared, close: { showingQueue = false })
                        .clearsBottomBar()
                }
                .navigationDestination(isPresented: $showingRequests) {
                    MessageRequestsView(model: model, highlighted: highlightedRequestID)
                        .clearsBottomBar()
                }
                .navigationDestination(isPresented: $searching) {
                    MessageSearchView(model: model, query: searchStart) { opened = $0 }
                        .clearsBottomBar()
                }
                #if DEBUG
                .navigationDestination(item: $model.sampleDestination) { target in
                    MessageSampleDestination(page: target) { model.sampleDestination = nil }
                }
                #endif
                .navigationDestination(item: $opened) { id in
                    ChatScreen(messages: model, chatID: id, onOpenAccount: onOpenAccount)
                        .clearsBottomBar()
                }
        }
        .tint(theme.accent.color)
        #if DEBUG && os(iOS)
        .transformEnvironment(\.photoChooser) { library in
            if let sampleLibrary { library = sampleLibrary }
        }
        #endif
        .onHomeShortcut(.newMessage, ready: model.phase == .ready) { composing = true }
        .onHomeShortcut(.searchMessages, ready: model.phase == .ready) { searching = true }
        .sheet(isPresented: $composing) {
            NewMessageView(model: model) { chat in
                composing = false
                if let chat {
                    model.onManualNavigation?()
                    opened = chat
                }
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker(longestVideo: VideoPrep.onceLongest, place: VideoFiles.take) { result in
                showingCamera = false
                switch result {
                case .photo(let data): compose(.photo(data: data))
                case .video(let url): compose(.video(url: url))
                case nil: pendingCameraRecipients = []
                }
            }
            .ignoresSafeArea()
        }
        #endif
        .photoChooser(isPresented: $showingOnceLibrary, kinds: .photosAndVideos) { media in
            switch media.first {
            case .photo(let data, _)?:
                compose(.photo(data: data))
            case .video(let url)?:
                compose(.video(url: url))
            case nil:
                pendingCameraRecipients = []
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $capture) { capture in
            OnceComposeSheet(
                payload: capture.payload,
                messages: model,
                recipients: capture.recipients,
                people: capture.people,
                onSent: { sentChats in
                    self.capture = nil
                    pendingCameraRecipients = []
                    if sentChats.count == 1, let first = sentChats.first {
                        model.onManualNavigation?()
                        opened = first
                    }
                },
                onCancel: {
                    self.capture = nil
                    pendingCameraRecipients = []
                }
            )
        }
        #else
        .sheet(item: $capture) { capture in
            OnceComposeSheet(
                payload: capture.payload,
                messages: model,
                recipients: capture.recipients,
                people: capture.people,
                onSent: { sentChats in
                    self.capture = nil
                    pendingCameraRecipients = []
                    if sentChats.count == 1, let first = sentChats.first {
                        model.onManualNavigation?()
                        opened = first
                    }
                },
                onCancel: {
                    self.capture = nil
                    pendingCameraRecipients = []
                }
            )
            .frame(minWidth: 420, minHeight: 620)
        }
        #endif
        .sheet(isPresented: $makingGroup) {
            NewGroupView(model: model) { chat in
                makingGroup = false
                if let chat {
                    model.onManualNavigation?()
                    opened = chat
                }
            }
        }
        .sheet(isPresented: $makingChannel) {
            NewChannelView(model: model) { chat in
                makingChannel = false
                if let chat {
                    model.onManualNavigation?()
                    opened = chat
                }
            }
        }
        .sheet(isPresented: $fixingBackup) {
            BackupFixSheet(model: model) { fixingBackup = false }
        }
        .sheet(isPresented: $showingBlocked) {
            if let list = model.blockList { BlockedPeopleSheet(list) { showingBlocked = false } }
        }
        .sheet(isPresented: $showingSettings) {
            MessageSettingsView(model: model, onBlocked: { leaveSettings { showingBlocked = true } },
                                onBackup: { leaveSettings(fixBackup) }, onDone: { showingSettings = false })
                .presentationDetents([.fraction(0.8), .large])
                .presentationDragIndicator(.visible)
        }
        .task { await model.connect() }
        .onAppear(perform: openRequested)
        #if DEBUG
        .sheet(isPresented: $sharingContactPicture) {
            shareSample?({ sharingContactPicture = false })
        }
        .task(id: model.phase == .ready) {
            guard model.phase == .ready, model.skipsAutomaticLoad else { return }
            // Let the list finish its opening transition before a sheet captures its backdrop.
            if DebugSampleAssets.page == "settings" || DebugSampleAssets.page == "blocked" {
                try? await Task.sleep(for: .milliseconds(450))
            }
            if !Task.isCancelled { openSamplePage() }
        }
        #endif
        .onChange(of: model.requestedChat) { openRequested() }
        .onChange(of: model.requestedRequestID, initial: true) { _, id in
            guard let id else { return }
            opened = nil
            searching = false
            showingRequests = true
            highlightedRequestID = id
        }
        .onChange(of: opened, initial: true) { model.openedChat = opened }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { model.notice = nil }
        }
    }

    #if DEBUG
    /// Opens the page a sample picture asks for.
    private func openSamplePage() {
        guard model.skipsAutomaticLoad, let page = DebugSampleAssets.page else { return }
        DebugSampleAssets.page = nil
        if let target = pictureLaunch.take(page, sample: model.isPicture) {
            switch target {
            case .newmsg: composing = true
            case .newchannel: makingChannel = true
            case .camera:
                pendingCameraRecipients = ["sample-dana"]
                if let data = DebugSampleAssets.picture(MessagePicture.scene) { compose(.photo(data: data)) }
            case .sharecard: sharingContactPicture = true
            case .outbox, .sharedList: model.sampleDestination = target
            case .broadcast, .thread, .disappear, .leavechat, .pcard, .openonce:
                DebugSampleAssets.page = page
                opened = target.room
            }
            return
        }
        switch page {
        case "requests": showingRequests = true
        case "search":
            searchStart = "stove"
            searching = true
        case "settings": showingSettings = true
        case "blocked": showingBlocked = true
        case "chat", "chatinfo", "voice", "attach", "attached", "pins", "report":
            DebugSampleAssets.page = page
            opened = page == "chatinfo" ? "sample-bookclub" : "sample-dana"
        default: break
        }
    }
    #endif

    /// Settings closes before the next sheet opens, because only one can be up.
    private func leaveSettings(_ next: @escaping () -> Void) {
        showingSettings = false
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            next()
        }
    }

    private func fixBackup() {
        switch model.keys {
        case .needsRecoveryKey, .canRestore: onOpenAccount?()
        case .failed: Task { await model.settleKeys() }
        default: fixingBackup = true
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle, .loading:
            SkeletonList(rows: 6)
                .statePage()
        case .failed(let reason):
            ProblemCard("Messages couldn't open", systemImage: "exclamationmark.bubble", detail: reason) {
                HeaderPill("Try again", isProminent: true) { Task { await model.connect() } }
            }
            .statePage()
        case .unavailable(let reason):
            MessagesStateView(systemImage: "bubble.left", title: "Messages isn't here yet", detail: reason)
        case .ready:
            list
                .pullsToRefresh(with: model.refresher)
        }
    }

    private var backupCheckFailed: Bool {
        if case .failed = model.keys { return true }
        return false
    }

    /// One chat row with its swipes (C2 / MSG-34): right to pin; left to archive or delete.
    /// Hold menu carries every action including mute (C3).
    private func swipeableRow(_ chat: ChatSummary, position: GlassGroupPosition) -> some View {
        let theme = Theme.current
        let isMuted = mutedChats.contains(chat.id)
        let isPinned = pinnedChats.contains(chat.id)
        let isArchived = archivedChats.contains(chat.id)
        return ChatRow(
            chat: chat,
            messages: model,
            inCard: true,
            isPinned: isPinned,
            isMuted: isMuted,
            onOpen: {
                model.onManualNavigation?()
                opened = chat.id
            }
        )
        .overlay(alignment: .bottom) {
            if position == .first || position == .middle { RowLine().offset(y: Space.s1) }
        }
        .glassGroupRow(position)
        .contextMenu {
            Button(chat.unread > 0 ? "Read" : "Unread", systemImage: chat.unread > 0 ? "envelope.open" : "envelope.badge") {
                Task { await model.setRead(chat, read: chat.unread > 0, defaults: placementDefaults) }
            }
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                model.setRoomPinned(chat.id, !isPinned, defaults: placementDefaults)
                pinnedChats = model.pinnedRooms(placementDefaults)
                archivedChats = ChatPlacement.archived(placementDefaults)
            }
            if !chat.isChannel {
                Button("Send open-once photo or video", systemImage: "camera") { startCapture(to: [chat.id]) }
            }
            Button(isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "bell" : "bell.slash") {
                Task { await model.setMuted(chat.id, !isMuted) }
            }
            Button(isArchived ? "Unarchive" : "Archive", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
                ChatPlacement.setArchived(chat.id, !isArchived, placementDefaults)
                archivedChats = ChatPlacement.archived(placementDefaults)
                pinnedChats = model.pinnedRooms(placementDefaults)
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                Haptics.play(.toggle)
                model.scheduleDeleteChat(chat, defaults: placementDefaults)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(chat.unread > 0 ? "Read" : "Unread", systemImage: chat.unread > 0 ? "envelope.open" : "envelope.badge") {
                Task { await model.setRead(chat, read: chat.unread > 0, defaults: placementDefaults) }
            }
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                model.setRoomPinned(chat.id, !isPinned, defaults: placementDefaults)
                pinnedChats = model.pinnedRooms(placementDefaults)
                archivedChats = ChatPlacement.archived(placementDefaults)
            }
            .tint(theme.accent.color)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) {
                Haptics.play(.toggle)
                model.scheduleDeleteChat(chat, defaults: placementDefaults)
            }
            Button(isArchived ? "Unarchive" : "Archive", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
                ChatPlacement.setArchived(chat.id, !isArchived, placementDefaults)
                archivedChats = ChatPlacement.archived(placementDefaults)
                pinnedChats = model.pinnedRooms(placementDefaults)
            }
            .tint(theme.textSecondary.color)
        }
    }

    private var list: some View {
        let theme = Theme.current
        let visibleChats = model.filtered("")
        let arranged = ChatPlacement.arrange(visibleChats, pinned: pinnedChats, archived: archivedChats, muted: mutedChats)
        let chats = model.listOrder(arranged.main)
        let requestCount = model.requests.count + model.messageRequests.count
        return List {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if isOffline || model.connection == .offline {
                        OfflineLine()
                    }
                    if model.refreshFailed {
                        FailedRefreshCard(hasSaved: !model.chats.isEmpty || requestCount > 0) { Task { await model.connect() } }
                    }
                    if let pending = model.undoDeleteChatInfo {
                        HStack(spacing: Space.s3) {
                            Text("Deleted “\(pending.title)”. Only goes for you.")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: 0)
                            HeaderPill("Undo", isProminent: true) {
                                model.undoDeleteChat(pending.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                    if let notice = model.notice {
                        Banner(text: notice)
                    }
                    if model.keys == .doesntOpen {
                        BackupPausedCard { fixingBackup = true }
                    } else if model.keys != .backedUp, let summary = model.keys.summary {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            Text(summary)
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            if model.keys == .needsRecoveryKey, let onOpenAccount {
                                // A raised pill, so it reads as something to tap rather than a heading.
                                HeaderPill("Recovery key", systemImage: "key", action: onOpenAccount)
                            } else if model.keys == .canRestore, let onOpenAccount {
                                HeaderPill(LockedMessage.restoreLabel, systemImage: "key", action: onOpenAccount)
                            }
                            if backupCheckFailed {
                                HeaderPill("Try the history backup again", systemImage: "arrow.clockwise") {
                                    Task { await model.settleKeys() }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                    if !composing {
                        RequestOffer(model: model)
                    }
                    if model.showsListSearch {
                        SearchBoxButton("Search") {
                            searchStart = ""
                            searching = true
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: Space.s3, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if requestCount > 0 {
                    Button {
                        highlightedRequestID = nil
                        showingRequests = true
                    } label: {
                        HStack(spacing: Space.s4) {
                            Image(systemName: "person")
                                .foregroundStyle(theme.plum.color)
                                .accessibilityHidden(true)
                            Text(requestCount == 1 ? "1 message request" : "\(requestCount) message requests")
                                .font(Typeface.tileRow.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: 0)
                            Chevron()
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s3)
                        .frame(maxWidth: .infinity, minHeight: Space.s8, alignment: .leading)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                    }
                    .buttonStyle(SoftPress())
                    .listRowInsets(EdgeInsets(top: Space.s1, leading: Space.s4, bottom: Space.s3, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                if chats.isEmpty && arranged.archived.isEmpty && !model.refreshFailed {
                    let offline = isOffline || model.connection == .offline
                    EmptyCard(offline ? "No messages saved here" : "No messages yet", systemImage: "bubble.left",
                              detail: offline ? "When you're back online, your messages can load again." : nil,
                              verticalPadding: Space.s8) {
                        HeaderPill("Message someone", isProminent: true) { composing = true }
                    }
                    .listRowInsets(EdgeInsets(top: Space.s2, leading: Space.s4, bottom: Space.s3, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                ForEach(Array(chats.enumerated()), id: \.element.id) { index, chat in
                    swipeableRow(chat, position: GlassGroupPosition(index: index, count: chats.count))
                }

                if !arranged.archived.isEmpty {
                    Button {
                        showingArchived.toggle()
                    } label: {
                        HStack(spacing: Space.s2) {
                            Image(systemName: "archivebox").accessibilityHidden(true)
                            Text("Archived").font(Typeface.body)
                            Spacer()
                            Text("\(arranged.archived.count)").font(Typeface.caption).monospacedDigit()
                            Image(systemName: showingArchived ? "chevron.up" : "chevron.down")
                                .font(Typeface.caption).accessibilityHidden(true)
                        }
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(minHeight: Space.s7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Archived, \(arranged.archived.count)")
                    .accessibilityHint(showingArchived ? "Hides archived chats" : "Shows archived chats")
                    .listRowInsets(EdgeInsets(top: Space.s3, leading: Space.s5, bottom: Space.s1, trailing: Space.s5))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if showingArchived {
                        ForEach(Array(arranged.archived.enumerated()), id: \.element.id) { index, chat in
                            swipeableRow(chat, position: GlassGroupPosition(index: index, count: arranged.archived.count))
                        }
                    }
                }

            }
            .listStyle(.plain)
            .contentMargins(.bottom, Self.listEndMargin, for: .scrollContent)
            .clippedAboveBar()
            .scrollContentBackground(.hidden)
            .topScrollFade()
            .environment(\.defaultMinListRowHeight, 0)
            .onAppear {
                pinnedChats = model.pinnedRooms(placementDefaults)
                archivedChats = ChatPlacement.archived(placementDefaults)
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                let pinned = model.pinnedRooms(placementDefaults)
                if pinnedChats != pinned { pinnedChats = pinned }
                let archived = ChatPlacement.archived(placementDefaults)
                if archivedChats != archived { archivedChats = archived }
            }
            .motion(Motion.snappy, value: model.requests)
            .motion(Motion.snappy, value: model.messageRequests)
            .motion(Motion.snappy, value: model.connection)
    }

    /// The list keeps New and More beside the left-aligned title.
    private var header: some View {
        let ready = model.phase == .ready
        return HStack(spacing: Space.s2) {
            Text("Messages").font(Typeface.display).lineLimit(1).minimumScaleFactor(0.45).accessibilityAddTraits(.isHeader)
            Spacer()
            if ready {
                HeaderMenu("New", systemImage: "plus") {
                    Button("New message", systemImage: "square.and.pencil") { composing = true }
                    Button("New group", systemImage: "person.3") { makingGroup = true }
                    Button("New broadcast channel", systemImage: "megaphone") { makingChannel = true }
                }
                settingsMenu
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s1)
    }

    private func compose(_ payload: OnceComposePayload) {
        capture = OnceCapture(payload: payload, recipients: pendingCameraRecipients, people: pendingCameraPeople)
    }

    private func startCapture(to recipients: [String]) {
        pendingCameraRecipients = recipients
        pendingCameraPeople = model.people(in: recipients)
        #if DEBUG && targetEnvironment(simulator)
        if model.isPicture, let data = DebugSampleAssets.picture(MessagePicture.scene) {
            compose(.photo(data: data))
            return
        }
        #endif
        #if os(iOS)
        if CameraPicker.isAvailable {
            showingCamera = true
            return
        }
        #endif
        showingOnceLibrary = true
    }

    private var settingsMenu: some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            AskTotalityMenuButton(context: AIAskContext(module: .messages))
            Divider()
            #if os(iOS)
            if (CameraPicker.isAvailable || model.isPicture) && model.chats.contains(where: { !$0.isChannel }) {
                Button("Camera", systemImage: "camera") { startCapture(to: []) }
            }
            #endif
            Button("Waiting to send", systemImage: "clock") {
                #if DEBUG
                if model.isPicture { model.sampleDestination = .outbox; return }
                #endif
                showingQueue = true
            }
            Button("Message settings", systemImage: "gearshape") { showingSettings = true }
        }
    }
}

/// A chat's face in a row: the person, or an icon for a group, a channel or a group's own channel.
struct ChatFace: View {
    let chat: ChatSummary?
    let title: String
    let messages: MessagesModel

    var body: some View {
        let theme = Theme.current
        if let person = chat?.otherPerson {
            PersonFace(photo: messages.people.profile(ofMatrixID: person)?.photo, name: title)
        } else if let chat, chat.isChannel {
            TileIconSquare("speaker.wave.2", color: theme.gold.color).accessibilityLabel("Broadcast channel")
        } else if let chat, chat.isGroup {
            if chat.photo == nil {
                TileIconSquare("person.2", color: theme.plum.color).accessibilityLabel("Group chat")
            } else {
                GroupAvatar(title: chat.title, location: chat.photo, messages: messages)
            }
        } else if chat == nil {
            TileIconSquare("number", color: theme.textSecondary.color)
        } else {
            PersonFace(photo: nil, name: title)
        }
    }
}

struct ChatRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let chat: ChatSummary
    let messages: MessagesModel
    /// Inside the chat list's one card, a row has no card of its own.
    var inCard = false
    var isPinned = false
    var isMuted = false
    var onOpen: (() -> Void)? = nil
    var onCamera: (() -> Void)? = nil

    var body: some View {
        let theme = Theme.current
        let unread = chat.unread > 0
        let title = self.title
        HStack(spacing: Space.s3) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            let mainContent = layout {
                ChatFace(chat: chat, title: title, messages: messages)
                VStack(alignment: .leading, spacing: Space.hairline + Space.hairline) {
                    Text(title)
                        .font(Typeface.tileRow.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    statusLine()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isPinned {
                    Image(systemName: "pin")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Pinned")
                }
                if isMuted {
                    Image(systemName: "bell.slash")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Muted")
                }
                if inCard, messages.draftPreviews[chat.id] != nil {
                    Image(systemName: "square.and.pencil")
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Draft")
                } else if let time = chat.lastActivity {
                    Text(MessagesTime.short(time))
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(alignment: .trailing)
                }
                if unread {
                    Text("\(chat.unread)")
                        .font(Typeface.micro.weight(.semibold))
                        .foregroundStyle(theme.accentOn.color)
                        .padding(.horizontal, Space.s1 + Space.s1 / 2)
                        .frame(minWidth: Space.s5 - Space.s1, minHeight: Space.s5 - Space.s1)
                        .background(theme.accent.color, in: Capsule())
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())

            if let onOpen {
                Button(action: onOpen) { mainContent }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(unread ? "Unread, \(title)" : title)
            } else {
                mainContent
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(unread ? "Unread, \(title)" : title)
            }

            if let onCamera {
                Button(action: onCamera) {
                    Image(systemName: "camera")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedIcon()
                        .frame(width: Space.s6 + Metric.selectionOutline, height: Space.s6 + Metric.selectionOutline)
                        .background(theme.highlight.color, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(TextPress())
                .accessibilityLabel("Send open-once photo or video to \(title)")
            }
        }
        .padding(.horizontal, inCard ? 0 : Space.s3)
        .padding(.vertical, inCard ? Space.s1 / 2 : Space.s3)
        .modifier(OwnCard(isOn: !inCard))
        .task(id: messages.phase == .ready) {
            if inCard, messages.phase == .ready { await messages.loadDraftPreview(chat.id) }
        }
    }

    @ViewBuilder
    private func statusLine() -> some View {
        let theme = Theme.current
        if inCard, let draft = messages.draftPreviews[chat.id] {
            Text("Draft: \(draft)")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        } else if let lastOnce = chat.lastOnce {
            HStack(spacing: Space.s2) {
                OnceMarkIcon(lastOnce: lastOnce.kind)
                    .foregroundStyle(lastOnce.isNew ? theme.accent.color : theme.textSecondary.color)
                Text(lastOnce.label)
                    .font(lastOnce.isNew ? Typeface.caption.weight(.medium) : Typeface.caption)
                    .foregroundStyle(lastOnce.isNew ? theme.textPrimary.color : theme.textSecondary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
        } else {
            // An unread message can take a moment to be opened, so the chat is never called empty meanwhile.
            Text(chat.lastLine ?? (chat.unread > 0 ? "New message" : "No messages yet"))
                .font(chat.unread > 0 ? Typeface.caption.weight(.medium) : Typeface.caption)
                .foregroundStyle(chat.unread > 0 ? theme.textPrimary.color : theme.textSecondary.color)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
    }

    /// A chat with one person goes by their profile's name once it's known.
    private var title: String {
        chat.otherPerson.flatMap { messages.people.profile(ofMatrixID: $0)?.name } ?? chat.title
    }
}

/// A row's own raised card, when it isn't already inside one.
private struct OwnCard: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
        } else {
            content
        }
    }
}

/// Where a photo from the camera goes: one of your chats (never broadcast channels).
struct ChooseChatView: View {
    let model: MessagesModel
    let onDone: (String?) -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: Space.s3) {
                    ForEach(model.chats.filter { !$0.isChannel && !$0.isCrowded }.oncePerPerson { !$0.isEmptied }) { chat in
                        Button { onDone(chat.id) } label: { ChatRow(chat: chat, messages: model) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Send photo to", close: "Cancel", onClose: { onDone(nil) })
        }
        .tint(theme.accent.color)
    }
}

/// Starts a small group by usernames.
struct NewGroupView: View {
    let model: MessagesModel
    let onDone: (String?) -> Void
    @State private var usernames = ""
    @State private var groupName = ""
    @State private var photo: Data?
    @State private var working = false
    /// Kept here: the chat list clears its own notices after a moment.
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    UsernameField(
                        people: model.people, text: $usernames, placeholder: "username, username", label: "Their usernames",
                        multiple: true, autofocus: true
                    )
                    Text("Up to \(GroupMembers.limit) people, you included. Each of them gets a request to accept.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    GroupFields(name: $groupName, photo: $photo)
                    if let problem {
                        Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                }
                .padding(Space.s4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .sheetHeader("New group", close: "Cancel", onClose: { onDone(nil) }) {
                if working {
                    ProgressView()
                } else {
                    HeaderPill("Start", isProminent: true, action: start)
                        .disabled(usernames.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .tint(theme.accent.color)
        .onChange(of: usernames) { problem = nil }
    }

    private func start() {
        guard !working else { return }
        working = true
        Task {
            let chat = await model.startGroup(with: usernames, name: groupName, photo: photo)
            working = false
            if let chat {
                onDone(chat)
            } else {
                problem = model.notice
                model.notice = nil
            }
        }
    }
}

extension MessagesModel {
    var showsListSearch: Bool { !chats.isEmpty || !requests.isEmpty || !messageRequests.isEmpty || refreshFailed }

    func listOrder(_ arranged: [ChatSummary]) -> [ChatSummary] {
        #if DEBUG
        // The picture shows the unread conversation above the pinned one.
        if skipsAutomaticLoad, !samplePins.isEmpty {
            return arranged.filter { $0.unread > 0 } + arranged.filter { $0.unread == 0 }
        }
        #endif
        return arranged
    }
}

struct OnceCapture: Identifiable {
    let payload: OnceComposePayload
    let recipients: [String]
    let people: [String: String]
    var id: OnceComposePayload.ID { payload.id }
}
