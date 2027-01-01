import SwiftUI
import UniformTypeIdentifiers
import TotalityCore
import TotalityUI

/// Opens a conversation and shows it, or says why it couldn't open.
struct ChatScreen: View {
    let messages: MessagesModel
    let chatID: String
    /// Opens Account, where the recovery key is entered.
    var onOpenAccount: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var chat: ChatModel?
    @State private var searchEvent: String?
    @State private var searchThread: String?
    @State private var appointmentMessageID: String?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let chat {
                ChatView(model: chat, messages: messages, onOpenAccount: onOpenAccount,
                         appointmentMessageID: appointmentMessageID, searchEvent: searchEvent, searchThread: searchThread, onGone: goBack)
            } else {
                VStack(spacing: Space.s2) {
                    HeaderButton(messages.managedChats[chatID] == nil ? "Back to Messages" : "Back to group", systemImage: "chevron.left", action: goBack)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s2)
                    if messages.managedChats[chatID] != nil {
                        if problem != nil {
                            MessagesStateView(systemImage: "exclamationmark.bubble", title: "Couldn’t open channel.",
                                              detail: "", action: MessagesStateAction(label: "Try again") {
                                problem = nil
                                attempt += 1
                            })
                        } else {
                            PageShape(.list).padding(.horizontal, Space.s4)
                        }
                    } else if let problem {
                        MessagesStateView(systemImage: "exclamationmark.bubble", title: "This chat couldn't open", detail: problem,
                                          action: MessagesStateAction(label: "Try again") { attempt += 1 })
                    } else {
                        PageShape(.list).padding(.horizontal, Space.s4)
                    }
                }
            }
        }
        .background(Backdrop())
        .edgeSwipeBack(goBack)
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: "\(chatID):\(attempt)") {
            problem = nil
            appointmentMessageID = messages.takeAppointmentMessage(in: chatID)
            do {
                let opened = try await messages.open(chatID)
                if let copy = await messages.takeContactDraft(in: chatID) {
                    opened.draft = opened.draft.isEmpty ? copy : opened.draft + "\n" + copy
                }
                guard !Task.isCancelled else {
                    opened.close()
                    return
                }
                if let target = messages.searchTarget, target.room == chatID {
                    searchEvent = target.event
                    searchThread = target.thread
                }
                chat = opened
            } catch MessagesError.notAChat(let place) {
                guard !Task.isCancelled else { return }
                goBack()
                if place != .request { messages.openElsewhere?(chatID, place) }
            } catch is CancellationError {
            } catch {
                problem = MessagesModel.describe(error)
            }
        }
        .onChange(of: messages.searchTarget?.event) {
            if let target = messages.searchTarget, target.room == chatID {
                searchEvent = target.event
                searchThread = target.thread
            } else {
                searchEvent = nil
                searchThread = nil
            }
        }
        .onDisappear { chat?.close() }
    }

    /// A group's channel goes back to its group; any other chat goes back to the list.
    private func goBack() {
        messages.onManualNavigation?()
        dismiss()
        if messages.managedChats[chatID] != nil { messages.backToGroup?(chatID) }
    }
}

struct ChatPresentation {
    let managed: Bool
    let thread: Bool

    func prompt(title: String) -> String {
        if thread { return "Reply" }
        return managed ? "Message \(title)" : "Message"
    }

    var quickCamera: Bool { !thread }
    var inlineSender: Bool { thread }
}

enum ChannelPinLocation {
    case menu, header

    init(count: Int) { self = count > 0 ? .header : .menu }
}

/// A conversation: messages oldest at the top, who's typing, and the box to write in.
struct ChatView: View {
    @Bindable var model: ChatModel
    let messages: MessagesModel
    var onOpenAccount: (() -> Void)? = nil
    var appointmentMessageID: String? = nil
    var searchEvent: String? = nil
    var searchThread: String? = nil
    @State private var jumped = false
    /// Goes back to the list from the header, or after leaving or blocking.
    let onGone: () -> Void
    @Environment(\.askTotality) private var askTotality
    @Environment(\.startVoiceCall) private var startVoiceCall
    @Environment(\.chatCalls) private var chatCalls
    @Environment(\.chatGroupInvites) private var groupInvites
    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @FocusState private var writing: Bool
    @Environment(\.openURL) private var parentOpenURL
    @Environment(\.openMention) private var openMention
    /// Things and dates picked from the @ list in this draft, turned into full mentions on send.
    @State private var picked: [PickedMention] = []
    @State private var openingCommand = false
    /// Freeze the selected mentions through sharing and delivery.
    @State private var sendingPicks: [PickedMention]?
    /// Your docs or lists mentioned in the message being sent, while the "can't open" sheet asks about them.
    @State private var askingAccess: [PickedMention] = []
    /// Notes shared from this chat whose cards haven't gone yet, by the private note's id.
    @State private var pendingShares: [UUID: String] = [:]
    /// Who the "can't open" sheet names, read when Send was pressed: exactly who a share goes to.
    @State private var askingPeople: [String] = []
    /// The draft as it was when Send was pressed. The sheet's answer applies only to exactly this.
    @State private var askingDraft: String?
    /// Shared notes whose card didn't send after the message did, with the title for the retry button.
    @State private var unsentCards: [UUID: (title: String, card: String, maybeSent: Bool)] = [:]
    /// The picks as they were when Send was pressed, checked with the draft before sharing.
    @State private var askingPicks: [PickedMention] = []
    @Environment(\.mentionSharing) private var mentionSharing
    /// A message being added to Tasks (step 4).
    @State private var taskDraft: TaskDraft?
    @State private var confirmingBlock = false
    /// A disappearing setting waiting for the person to confirm it.
    @State private var showingTimer = false
    @State private var channelDetails = false
    @State private var confirmingLeave = false
    @State private var editingGroup = false
    @State private var invitingToChannel = false
    @State private var showingInfo = false
    @State private var viewing: ChatMessage?
    @State private var viewingOnce: ChatMessage?
    @State private var composeOnce: OnceComposePayload?
    @State private var showingOncePhotos = false
    @State private var deleting: ChatMessage?
    @State private var showingCamera = false
    @State private var showingCameraForCompose = false
    @State private var showingPhotos = false
    @State private var showingReader = false
    @State private var showingEvents = false
    @Environment(\.chatEventChoices) private var eventChoices
    @State private var showingFiles = false
    @State private var importing = false
    @State private var reviewing = false
    @State private var approved = false
    /// The newest message is on screen. New ones scroll into view only then, so reading back isn't interrupted.
    @State private var atBottom = true
    /// The chat has been shown at its newest message once, after it first loaded.
    @State private var startedAtBottom = false
    @State private var atTop = true
    @State private var heldTop: ChatTop?
    @State private var pinHeight: CGFloat = 0
    @State private var openedAppointmentMessage = false
    @State private var appointmentLookup: AppointmentMessageLookup?
    @State private var appointmentAttempt = 0
    @State private var searching = false
    @State private var showingPins = false
    @State private var reportingChat = false
    /// They were blocked with the report, so there's no chat to come back to.
    @State private var leavesAfterReport = false
    @State private var showingVoiceRecorder = false
    @State private var voiceRecorder = VoiceRecorder()
    @State private var voiceStart: Task<Void, Never>?
    @State private var voiceOffset: CGFloat = 0
    @State private var voiceHeld = false
    @State private var threadSheet: ThreadDestination?
    @State private var pinJump: String?
    /// Whose profile is open, by Matrix ID.
    @State private var showingPerson: ShownPerson?

    #if DEBUG
    /// Opens the page a sample picture asks for.
    private func openSamplePage() {
        guard model.chatID.hasPrefix("sample-"), let page = DebugSampleAssets.page else { return }
        DebugSampleAssets.page = nil
        switch page {
        case "disappear": showingTimer = true
        case "leavechat": confirmingLeave = true
        case "pcard": showingPerson = ShownPerson(id: MessagesModel.sampleID("dana_whitfield"))
        case "openonce": viewingOnce = MessagePicture.viewerMessage
        case "chatinfo": showingInfo = true
        case "attach": showingPhotos = true
        case "pins": showingPins = true
        case "report": reportingChat = true
        case "voice":
            voiceRecorder.applySample()
            showingVoiceRecorder = true
        default: break
        }
    }
    #endif

    private func oncePreview(_ message: ChatMessage) -> Data? {
        #if DEBUG
        if messages.isPicture, message.viewOnce, case .photo = message.kind {
            return DebugSampleAssets.picture(MessagePicture.scene) ?? Data()
        }
        #endif
        return nil
    }

    private func mediaViewer(_ message: ChatMessage) -> some View {
        ChatMediaViewer(start: message, model: model, name: { $0.isOwn ? "You" : messages.people.name(ofMatrixID: $0.sender) }) { viewing = nil }
    }

    private var presentation: ChatPresentation {
        ChatPresentation(managed: model.isManaged, thread: model.threadRoot != nil)
    }

    private var liveTop: ChatTop {
        ChatTop(hasPins: !model.pins.isEmpty, pinFailed: model.pinUpdateFailed,
                earlier: messages.earlierRooms[model.chatID],
                timerBy: model.disappearing == .off ? nil : model.disappearingChangedBy)
    }

    private var top: ChatTop { liveTop.displayed(atTop: atTop, held: heldTop) }

    var keepsEncryptionVisible: Bool {
        model.channelAccess == nil && model.threadRoot == nil && top.hasPins
    }

    private func transcript(minHeight: CGFloat) -> some View {
        let theme = Theme.current
        let history = model.messages
        let calendar = Calendar.current
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Metric.tileGap) {
                    if model.threadRoot == nil, let earlier = top.earlier {
                        HeaderPill("Earlier messages", systemImage: "clock") {
                            messages.managedChats[earlier] = "Earlier messages"
                            messages.requestedChat = earlier
                        }
                    }
                    if model.channelAccess == nil && model.threadRoot == nil && !keepsEncryptionVisible {
                        EncryptionNote(isGroup: model.isGroup && !model.isManaged)
                    }
                    if !model.extraPeople.isEmpty {
                        ExtraPeopleNote(people: model.extraPeople, with: model.otherPerson)
                    }
                    if let who = top.timerBy {
                        DisappearingNote(changedBy: who == model.ownUserID ? "You" : messages.people.name(ofMatrixID: who))
                    }
                    if history.isEmpty && (model.threadRoot != nil || chatCalls[model.chatID]?.isEmpty != false) {
                        if model.isManaged {
                            // A thread always has the message it's about, so an empty one is still opening.
                            if model.loaded, model.threadRoot == nil {
                                EmptyCard("Start the conversation", systemImage: "bubble.left.and.bubble.right")
                                    .padding(.top, Space.s3)
                            } else {
                                PageShape(.list)
                            }
                        } else if model.loaded {
                            Text(model.channelAccess == nil ? "No messages yet. Say hello." : "No posts yet.")
                                .font(Typeface.tileRow)
                                .foregroundStyle(theme.textSecondary.color)
                                .multilineTextAlignment(.center)
                                .padding(.top, Space.s3)
                        } else {
                            PageShape(.list)
                                .padding(.top, Space.s3)
                        }
                    }
                    if model.loaded || !history.isEmpty { callRows(after: nil, before: history.first) }
                    ForEach(Array(history.enumerated()), id: \.element.id) { index, message in
                        let previous = index > history.startIndex ? history[index - 1] : nil
                        let next = index + 1 < history.endIndex ? history[index + 1] : nil
                        let callsBetween = previous.map { !ChatTranscript.calls(chatCalls[model.chatID] ?? [], after: $0, before: message).isEmpty } ?? false
                        let grouped = !callsBetween && ChatTranscript.groups(previous, message, calendar: calendar)
                        VStack(spacing: Metric.tileBleed) {
                            if (index > 0 || (model.channelAccess == nil && model.threadRoot == nil)), ChatTranscript.startsDay(message, after: previous, calendar: calendar) {
                                dayHeading(message.time, calendar: calendar)
                            }
                            bubble(
                                message,
                                sameSender: ChatTranscript.sameRun(previous, message, calendar: calendar),
                                joinsPrevious: ChatTranscript.groups(previous, message, calendar: calendar),
                                joinsNext: ChatTranscript.groups(message, next, calendar: calendar),
                                showsSeen: model.showsReceipts && message.seen && !history[(index + 1)...].contains { $0.isOwn && $0.seen }
                            )
                            if let root = model.threadRoot, message.matrixEventID == root {
                                let count = message.threadActivity?.count ?? max(0, history.count - 1)
                                Text(count == 1 ? "1 reply" : "\(count) replies")
                                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                                    .frame(maxWidth: .infinity).padding(.vertical, Space.s2)
                            }
                            if model.isManaged, model.threadRoot == nil, let root = message.matrixEventID,
                               let activity = message.threadActivity, activity.count > 0 {
                                Button { threadSheet = ThreadDestination(root: root) } label: {
                                    ThreadLabel(activity: activity).underline().touchTarget()
                                }
                                .buttonStyle(.plain)
                                .frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
                            }
                            callRows(after: message, before: next)
                        }
                        // The stack leaves the even gap; grouped words take most of it back.
                        .padding(.top, ChatTranscript.gap(grouped: grouped) - Metric.tileGap)
                        .id(message.id)
                    }
                    if let groupInvites, !model.isGroup, model.threadRoot == nil, let person = model.otherPerson.flatMap(MessagesPeople.handle(of:)) {
                        ForEach(groupInvites.from(person)) { GroupInviteCard(invite: $0, hooks: groupInvites) }
                    }
                    if !model.typing.isEmpty {
                        Text(model.typing.count == 1 ? "\(model.typing[0]) is typing…" : "Several people are typing…")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("typing")
                    }
                    // Seen only while the bottom of the chat is on screen.
                    Color.clear
                        .frame(height: Space.hairline)
                        .id(ChatScroll.bottom)
                        .onGeometryChange(for: Bool.self) {
                            let y = $0.frame(in: .scrollView(axis: .vertical)).minY
                            return y >= 0 && y <= minHeight + Space.hairline
                        } action: { atBottom = $0 }
                        .onDisappear { atBottom = false }
                }
                .padding(.horizontal, Space.s4)
                // Room under the fade, so the first message is whole when scrolled to the top.
                .padding(.top, keepsEncryptionVisible ? Space.s5 : Space.s3)
                .padding(.bottom, keepsEncryptionVisible ? Space.s1 : Space.s3)
                .frame(minHeight: minHeight, alignment: model.transcriptAlignment)
                .onGeometryChange(for: Bool.self) {
                    $0.frame(in: .scrollView(axis: .vertical)).minY >= -1
                } action: { isTop in
                    // reportsAtTop uses scroll geometry starting with iOS 18.
                    if #unavailable(iOS 18, macOS 15) { atTop = isTop }
                }
            }
            .reportsAtTop($atTop)
            .onChange(of: atTop) { _, isTop in heldTop = isTop ? nil : liveTop }
            .chatAnchor(thread: model.threadRoot != nil, atBottom: atBottom)
            .bottomScrollFade()
            .onChange(of: searchEvent) {
                jumped = false
            }
            .task(id: "\(model.loaded)-\(searchEvent ?? "")-\(model.messages.count)") {
                guard model.loaded, !jumped, let searchEvent else { return }
                if let searchThread {
                    threadSheet = ThreadDestination(root: searchThread, event: searchEvent)
                    jumped = true
                    if messages.searchTarget?.room == model.chatID && messages.searchTarget?.event == searchEvent {
                        messages.searchTarget = nil
                    }
                    return
                }
                do {
                    if searchEvent.hasPrefix("$") {
                        try await model.seek(searchEvent)
                        try Task.checkCancellation()
                        let live = model.messages.first { item in
                            item.matrixEventID == searchEvent && item.kind != .deleted
                        }
                        if let live {
                            jumped = true
                            startedAtBottom = true
                            if messages.searchTarget?.room == model.chatID && messages.searchTarget?.event == searchEvent {
                                messages.searchTarget = nil
                            }
                            proxy.scrollTo(live.id, anchor: .center)
                        } else {
                            // Keep searchTarget pending across cache misses so retry resolves when it arrives (#3).
                            // AlertRouter shows the single shared "Still arriving" banner.
                        }
                    } else {
                        // A call UUID resolves only against a matching call/timeline record; never substitute an unrelated message (#8).
                        let callEntry = model.messages.first { item in
                            guard item.kind != .deleted else { return false }
                            if item.id.contains(searchEvent) { return true }
                            if item.matrixEventID == searchEvent { return true }
                            return item.body.localizedCaseInsensitiveContains(searchEvent)
                        }
                        if let callEntry {
                            jumped = true
                            startedAtBottom = true
                            if messages.searchTarget?.room == model.chatID && messages.searchTarget?.event == searchEvent {
                                messages.searchTarget = nil
                            }
                            proxy.scrollTo(callEntry.id, anchor: .center)
                        }
                    }
                } catch {
                    if !Task.isCancelled { model.notice = "Couldn’t open this message." }
                }
            }
            .task(id: "\(model.loaded)-\(messages.openAtFirstUnreadChat ?? "")-\(model.messages.count)") {
                guard model.loaded, !jumped, searchEvent == nil,
                      messages.openAtFirstUnreadChat == model.chatID else { return }
                let unreadCount = messages.chats.first(where: { $0.id == model.chatID })?.unread ?? 0
                let incoming = model.messages.filter { !$0.isOwn && $0.kind != .deleted }
                guard unreadCount > 0, !incoming.isEmpty else {
                    messages.openAtFirstUnreadChat = nil
                    return
                }
                let index = max(0, incoming.count - unreadCount)
                jumped = true
                startedAtBottom = true
                messages.openAtFirstUnreadChat = nil
                proxy.scrollTo(incoming[index].id, anchor: .top)
            }
            .onChange(of: history.last?.id, initial: true) { previous, newest in
                guard let last = history.last else { return }
                guard ChatScroll.canFollow(searching: searchEvent != nil && !jumped,
                                           appointment: appointmentMessageID != nil && !openedAppointmentMessage,
                                           unread: messages.openAtFirstUnreadChat == model.chatID) else { return }
                if !startedAtBottom {
                    startedAtBottom = true
                    // Saved rows already start at the default anchor. Only a first asynchronous
                    // page needs positioning. Never schedule a second jump after a seek.
                    if model.threadRoot == nil, previous != newest { proxy.scrollTo(ChatScroll.bottom, anchor: .bottom) }
                } else if previous != newest, ChatScroll.follows(atBottom: atBottom, newestIsOwn: last.isOwn) {
                    if model.loaded {
                        withMotion(Motion.snappy) { proxy.scrollTo(ChatScroll.bottom, anchor: .bottom) }
                    } else {
                        proxy.scrollTo(ChatScroll.bottom, anchor: .bottom)
                    }
                }
            }
            .onChange(of: pinJump) {
                guard let target = pinJump else { return }
                pinJump = nil
                guard let live = model.messages.first(where: { $0.matrixEventID == target && $0.canPin }) else {
                    model.notice = "This message was deleted"
                    return
                }
                startedAtBottom = true
                withMotion(Motion.snappy) { proxy.scrollTo(live.id, anchor: .center) }
            }
            .onChange(of: model.typing.isEmpty) {
                if atBottom { withMotion(Motion.snappy) { proxy.scrollTo(ChatScroll.bottom, anchor: .bottom) } }
            }
            .task(id: model.loaded ? appointmentAttempt : nil) {
                guard model.loaded, let appointmentMessageID else { return }
                appointmentLookup = nil
                openedAppointmentMessage = false
                let result = await model.appointmentMessage(appointmentMessageID)
                guard !Task.isCancelled else { return }
                if case .available(let source) = result,
                   let live = model.messages.first(where: {
                       $0.matrixEventID == source.matrixEventID && $0.appointmentText == source.appointmentText
                   }) {
                    withMotion(Motion.snappy) { proxy.scrollTo(live.id, anchor: .center) }
                    appointmentLookup = nil
                } else {
                    appointmentLookup = result
                }
                startedAtBottom = true
                openedAppointmentMessage = true
            }
            .refreshable { await model.loadEarlier() }
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            Group {
                if model.threadRoot != nil {
                    PageBarTitle("Thread", detail: model.title)
                        .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                        .overlay(alignment: .leading) {
                            HeaderButton("Close", systemImage: "chevron.left") {
                                messages.onManualNavigation?()
                                onGone()
                            }
                        }
                } else {
                    chatHeader
                }
            }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            if top.pinFailed {
                Banner(text: "Couldn’t update pins.").padding(.horizontal, Space.s4).padding(.top, Space.s2)
            }
            if top.hasPins, let latest = model.pins.first {
                GlassGroup {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "pin")
                            .font(Typeface.callout)
                            .foregroundStyle(Theme.current.gold.color)
                            .accessibilityHidden(true)
                        pinButton(latest, compact: true)
                        Button { showingPins = true } label: {
                            Text("\(model.pins.count)")
                                .font(Typeface.caption.monospacedDigit())
                                .foregroundStyle(Theme.current.textSecondary.color)
                                .touchTarget()
                        }
                        .buttonStyle(TextPress())
                        .accessibilityLabel(model.pins.count == 1 ? "1 pinned message" : "\(model.pins.count) pinned messages")
                    }
                }
                // Pinned over the chat, so it stops growing before it covers it.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pinHeight = $0 }
            } else if top.hasPins {
                // An unsent pin vanishes immediately, but its space waits until the top.
                Color.clear.frame(height: pinHeight).accessibilityHidden(true)
            }
            if keepsEncryptionVisible {
                EncryptionNote(isGroup: model.isGroup && !model.isManaged)
            }
            if appointmentMessageID != nil {
                appointmentSourceCard
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
            }
            GeometryReader { viewport in
                transcript(minHeight: viewport.size.height)
            }
            // Older messages soften out as they reach the header, rather than being cut off.
            .topEdgeFade(Space.s5)
            if let failure = model.sendFailure {
                HStack(spacing: Space.s2) {
                    Banner(text: "Not sent. " + failure)
                    HeaderPill("Try again") { requestSend() }
                }.padding(.horizontal, Space.s4)
            } else if let notice = model.notice {
                Banner(text: notice).padding(.horizontal, Space.s4)
            }
            ForEach(unsentCards.sorted(by: { $0.value.title < $1.value.title }), id: \.key) { id, unsent in
                Button(unsent.maybeSent ? "Not in the chat? Send the link to “\(unsent.title)” again"
                                        : "Send the link to “\(unsent.title)” again", systemImage: "arrow.clockwise") {
                    Task {
                        switch await model.sendShareCard(unsent.card) {
                        case .sent: unsentCards[id] = nil
                        case .unknown: unsentCards[id]?.maybeSent = true
                        case .failed: break
                        }
                    }
                }
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(.horizontal, Space.s4)
            }
            if model.editingEvent == nil, let reply = model.replyingTo {
                ReplyBar(message: reply) { model.replyingTo = nil }
            }
            if let root = model.threadRoot, model.messages.contains(where: { $0.matrixEventID == root && $0.kind == .deleted }) {
                EmptyView()
            } else if let access = model.channelAccess, !access.canPost {
                ChannelFollowerBar { emoji in
                    guard let post = model.latestReactablePost else { return }
                    Task { await model.toggleReaction(emoji, on: post) }
                }.disabled(!access.canReact || model.latestReactablePost == nil)
            } else if model.isReadOnly {
                Label(ChannelLabels.readOnly, systemImage: "eye")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .frame(maxWidth: .infinity)
                    .padding(Space.s4)
                    .background(Backdrop())
            } else if model.editingEvent != nil {
                editComposer
            } else {
                if writing, let typed = MentionText.typing(model.draft) {
                    MentionPicker(query: typed) { mention in
                        let (draft, pick) = MentionText.picking(mention, into: model.draft, picked: picked)
                        picked.append(pick)
                        model.draft = draft
                    }
                        .padding(.horizontal, Space.s4)
                        .transition(.opacity)
                }
                composerControls
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let mention = Mention(url: url) else {
                parentOpenURL(url)
                return .handled
            }
            if case .person(let handle) = mention {
                showingPerson = ShownPerson(id: "@\(handle):\(MailDomain.name)")
            } else {
                openMention?(mention)
            }
            return .handled
        })
        .navigationTitle(chatTitle)
        .task {
            // Reply on the home square opens the chat ready to write.
            if messages.requestedWriting == model.chatID {
                messages.requestedWriting = nil
                writing = true
            }
            await model.start(markingRead: !messages.isPicture)
            #if DEBUG
            openSamplePage()
            #endif
        }
        #if DEBUG
        // A sample chat shows a message that waits for a connection.
        .transformEnvironment(\.isOffline) { if model.chatID == "sample-dana" { $0 = true } }
        #endif
        .task(id: otherSenders) {
            // Group members' names and photos; the one other person in a chat is fetched by the list.
            guard model.isGroup else { return }
            await messages.people.want(matrixIDs: Array(otherSenders))
        }
        .sheet(item: $threadSheet) { destination in
            ChannelThreadSheet(channel: model, messages: messages, onOpenAccount: onOpenAccount,
                               initialRoot: destination.root, searchEvent: destination.event)
        }
        .sheet(isPresented: $showingPins) { pinsSheet }
        .sheet(isPresented: $reportingChat) {
            UnifiedReportSheet(
                target: .chat(name: chatTitle),
                onReport: { reason in
                    await model.report(reason.sentence)
                },
                onBlock: model.otherPerson.map { person in
                    { if await messages.block(person: person, leaving: model.chatID) { leavesAfterReport = true; return true } else { return false } }
                },
                onImpersonation: { await model.report("Reported for impersonation") },
                onClose: {
                    reportingChat = false
                    if leavesAfterReport { onGone() }
                }
            )
        }
        .overlay(alignment: .bottom) {
            if showingVoiceRecorder {
                BottomDock {
                    VoiceRecordSheet(recorder: voiceRecorder, startsAutomatically: false, dragX: voiceOffset,
                                     onSend: sendVoice, onKeep: model.keepRecording, onCancel: cancelVoice)
                        .frame(maxHeight: VoiceRecordSheet.panelHeight)
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        .onAppear { VoicePlaybackController.shared.show(model.chatID) }
        .onDisappear {
            cancelVoice()
            VoicePlaybackController.shared.hide(model.chatID)
        }
        .sheet(item: $showingPerson) { personSheet($0) }
        .photoChooser(isPresented: $showingPhotos, kinds: .photosAndVideos, limit: 10, oneAtATime: true, sources: attachRows) { media in
            importing = true
            defer { importing = false }
            if media.isEmpty { model.notice = "Couldn’t open the selection." }
            for choice in media {
                switch choice {
                case .video(let url): await model.attachFile(url, video: true)
                case .photo(let data, let type): model.attachPhoto(data, type: type)
                }
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $viewing) { mediaViewer($0) }
        #else
        .sheet(item: $viewing) { mediaViewer($0) }
        #endif
        #if os(iOS)
        .fullScreenCover(item: $viewingOnce) { message in
            let senderName = messages.people.name(ofMatrixID: message.sender)
            let senderPhoto = messages.people.profile(ofMatrixID: message.sender)?.photo
            OnceFullscreenViewer(
                message: message,
                model: model,
                senderName: senderName,
                senderPhoto: senderPhoto,
                onReplyText: { target in
                    model.replyingTo = target
                    writing = true
                },
                onReplyCamera: {
                    startOnceCapture()
                },
                onClose: { viewingOnce = nil },
                previewData: oncePreview(message)
            )
        }
        #else
        .sheet(item: $viewingOnce) { message in
            let senderName = messages.people.name(ofMatrixID: message.sender)
            let senderPhoto = messages.people.profile(ofMatrixID: message.sender)?.photo
            OnceFullscreenViewer(
                message: message,
                model: model,
                senderName: senderName,
                senderPhoto: senderPhoto,
                onReplyText: { target in
                    model.replyingTo = target
                    writing = true
                },
                onReplyCamera: {
                    startOnceCapture()
                },
                onClose: { viewingOnce = nil },
                previewData: oncePreview(message)
            )
            .frame(minWidth: 420, minHeight: 620)
        }
        #endif
        .photoChooser(isPresented: $showingOncePhotos, kinds: .photosAndVideos) { media in
            switch media.first {
            case .photo(let data, _)?:
                composeOnce = .photo(data: data)
            case .video(let url)?:
                composeOnce = .video(url: url)
            case nil:
                model.notice = "That photo couldn't be opened."
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $composeOnce) { payload in
            OnceComposeSheet(
                payload: payload,
                messages: messages,
                recipients: [model.chatID],
                people: model.otherPerson.map { [model.chatID: $0] } ?? [:],
                onSent: { _ in composeOnce = nil },
                onCancel: { composeOnce = nil }
            )
        }
        #else
        .sheet(item: $composeOnce) { payload in
            OnceComposeSheet(
                payload: payload,
                messages: messages,
                recipients: [model.chatID],
                people: model.otherPerson.map { [model.chatID: $0] } ?? [:],
                onSent: { _ in composeOnce = nil },
                onCancel: { composeOnce = nil }
            )
            .frame(minWidth: 420, minHeight: 620)
        }
        #endif
        .addToTasksSheet($taskDraft, maker: messages.taskMaker) { made in model.notice = made.line }
        .sheet(isPresented: $invitingToChannel) {
            InviteToChannelView(model: messages, chat: model.chatID, members: model.channelMembers, invited: model.channelInvited) { invitingToChannel = false }
        }
        .navigationDestination(isPresented: $showingInfo) {
            ChatInfoView(chat: model, messages: messages, onLeft: { showingInfo = false; onGone() }, onDone: { showingInfo = false })
        }
        .sheet(isPresented: $editingGroup) {
            GroupDetailsView(chat: model, messages: messages) { editingGroup = false }
        }
    }

    private func pinButton(_ message: ChatMessage, compact: Bool) -> some View {
        Button {
            showingPins = false
            pinJump = message.matrixEventID
        } label: {
            HStack(spacing: Space.s2) {
                if !compact {
                    PersonFace(photo: messages.people.profile(ofMatrixID: message.sender)?.photo,
                               name: messages.people.name(ofMatrixID: message.sender))
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(message.body).font(compact ? Typeface.tileRow : Typeface.tileRow.weight(.semibold)).lineLimit(compact ? 1 : nil)
                    if !compact {
                        Text(message.pinDetail(sender: messages.people.name(ofMatrixID: message.sender)))
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                    }
                }
                if !compact && message.isDocumentPin { Spacer(minLength: 0); Chevron() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var pinsSheet: some View {
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                if model.pinsLoading || !model.loaded {
                    ProgressView("Loading pins…")
                } else if model.pinsFailed {
                    ProblemCard("Couldn’t load pins", systemImage: "pin", detail: "Check your connection, then try again.") {
                        HeaderPill("Try again", isProminent: true) { model.reloadPins() }
                    }
                } else if model.pins.isEmpty {
                    EmptyCard("No pins yet", systemImage: "pin")
                } else {
                    if model.pinUpdateFailed { Banner(text: "Couldn’t update pins.") }
                    GlassGroup {
                        ForEach(Array(model.pins.enumerated()), id: \.element.id) { index, message in
                            if index > 0 { RowLine() }
                            pinButton(message, compact: false)
                                .contextMenu {
                                    if model.canManagePins {
                                        Button("Unpin", systemImage: "pin.slash") {
                                            Task { await model.setPin(message, pinned: false) }
                                        }.disabled(model.updatingPin)
                                    }
                                }
                                .padding(.vertical, Space.s2)
                        }
                    }
                }
            }
            .padding(Space.s4)
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheetHeader("Pinned", onClose: { showingPins = false })
        .presentationDetents([.height(Space.s8 * 3 + Space.s5), .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var appointmentSourceCard: some View {
        switch appointmentLookup {
        case .available(let message) where model.canShowAppointmentMessage(message):
            GlassGroup {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Appointment message").font(Typeface.caption)
                    ScrollView {
                        Text(message.body).font(Typeface.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: Space.s8 * 3)
                    Text(message.time.formatted(date: .abbreviated, time: .shortened))
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                    HeaderPill("Close") { appointmentLookup = nil }
                }
            }
        case .deleted:
            Banner(text: "The appointment message was deleted.")
        case .unavailable, .available:
            HStack(spacing: Space.s2) {
                Banner(text: "The appointment message couldn’t open.")
                HeaderPill("Try again") { appointmentAttempt += 1 }
            }
        case nil:
            if !openedAppointmentMessage { ProgressView("Opening appointment message…").font(Typeface.caption) }
        }
    }

    var body: some View {
        conversation
        .sheet(isPresented: $channelDetails) {
            if let access = model.channelAccess {
                ChannelNote(access: access, followers: model.channelFollowers, invited: model.channelInvited)
                    .padding(Space.s4).sheetHeader("Channel details", onClose: { channelDetails = false }).halfSheet()
            }
        }
        .sheet(isPresented: $showingTimer) { DisappearingSheet(chat: model, messages: messages) }
        .confirmationDialog(
            "Block \(model.otherPerson.map(MessagesUsername.display) ?? "them")?",
            isPresented: $confirmingBlock, titleVisibility: .visible
        ) {
            Button("Block", role: .destructive) {
                guard let person = model.otherPerson else { return }
                Task { if await messages.block(person: person, leaving: model.chatID) { onGone() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You stop being friends, this chat closes, and nothing from them reaches you in Social, Messages or Mail. They aren't told. You can unblock them from Messages' menu.")
        }
        .sheet(isPresented: $confirmingLeave) {
            LeaveChatSheet(chat: model, messages: messages, onLeft: onGone)
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showingCamera) {
            let maxDuration = showingCameraForCompose ? VideoPrep.onceLongest : VideoPrep.longest
            CameraPicker(longestVideo: maxDuration, place: VideoFiles.take) { result in
                showingCamera = false
                let routeToCompose = showingCameraForCompose
                showingCameraForCompose = false
                switch result {
                case .photo(let data):
                    if routeToCompose {
                        composeOnce = .photo(data: data)
                    } else {
                        model.attachPhoto(data)
                    }
                case .video(let url):
                    if routeToCompose {
                        composeOnce = .video(url: url)
                    } else {
                        Task { await model.attachFile(url, video: true) }
                    }
                case nil: break
                }
            }
            .ignoresSafeArea()
        }
        #endif
        .confirmationDialog(
            "Delete this message for everyone?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { message in
            Button("Delete for everyone", role: .destructive) {
                Task { await model.delete(message) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It's removed from this chat on every device that still has it. Someone may already have seen it.")
        }
    }

    /// Missed and dropped calls, where they happened, each with Call back.
    @ViewBuilder private func callRows(after message: ChatMessage?, before next: ChatMessage?) -> some View {
        if model.threadRoot == nil, let calls = chatCalls[model.chatID] {
            ForEach(ChatTranscript.calls(calls, after: message, before: next)) { call in
                HStack(spacing: Space.s3) {
                    Image(systemName: call.symbol)
                        .foregroundStyle(Theme.current.danger.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.hairline * 2) {
                        Text(call.title).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                        Text(call.detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if let startVoiceCall {
                        HeaderPill("Call back", isProminent: true) { startVoiceCall(model.chatID) }
                    }
                }
                .itemCard()
            }
        }
    }

    private func dayHeading(_ date: Date, calendar: Calendar) -> some View {
        let time = date.formatted(date: .omitted, time: .shortened)
        let heading = calendar.isDateInToday(date) ? "Today \(time)" : date.formatted(date: .abbreviated, time: .shortened)
        return Text(heading)
            .font(Typeface.tileDetail)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.s1)
            .accessibilityAddTraits(.isHeader)
    }

    private func bubble(_ message: ChatMessage, sameSender: Bool, joinsPrevious: Bool, joinsNext: Bool, showsSeen: Bool) -> some View {
        let people = messages.people
        let opensSender = model.isGroup && MessagesPeople.handle(of: message.sender) != nil
        return Bubble(
            message: message,
            model: model,
            showsSender: model.channelAccess == nil && !message.isOwn && !sameSender && (model.isGroup || message.sender != model.otherPerson),
            senderName: people.name(ofMatrixID: message.sender),
            senderPhoto: model.isGroup ? people.profile(ofMatrixID: message.sender)?.photo : nil,
            onOpenSender: opensSender ? { showingPerson = ShownPerson(id: message.sender) } : nil,
            showsSeen: showsSeen,
            joinsPrevious: joinsPrevious,
            joinsNext: joinsNext,
            isNewest: message.id == model.messages.last?.id,
            onRetry: { Task { await model.retry(message) } },
            onOpenPhoto: {
                if message.viewOnce, !message.isSavedOnce {
                    viewingOnce = message
                } else {
                    viewing = message
                }
            },
            onReply: {
                model.replyingTo = message
                writing = true
            },
            onThread: model.isManaged && model.threadRoot == nil && message.canPin && message.canReply ? {
                if let root = message.matrixEventID { threadSheet = ThreadDestination(root: root) }
            } : nil,
            onDelete: { deleting = message },
            onAddToTasks: messages.taskMaker == nil || message.kind == .deleted || message.isOnceNotice ? nil : { taskDraft = draft(for: message) },
            onAddToCalendar: calendarHandoffs.draftAppointment == nil || message.appointmentText == nil || message.matrixEventID == nil ? nil : {
                addToCalendar(message)
            },
            onAskTotality: askTotality == nil || message.kind == .deleted || message.isOnceNotice
                || message.viewOnce || message.onceGone || SharedContentLink.parse(message.body)?.roomLink != nil ? nil : {
                guard messages.selectForAsk(in: model) else { return }
                askTotality?(AIAskContext(
                    id: model.askID(for: message), module: .messages
                ))
            },
            keys: messages.keys,
            onRestore: onOpenAccount,
            resolveName: { id in
                if id == model.ownUserID || id == "you" { return "you" }
                return people.name(ofMatrixID: id)
            }
        )
    }

    private func addToCalendar(_ message: ChatMessage) {
        guard let current = model.messages.first(where: { $0.id == message.id }),
              let text = current.appointmentText, let eventID = current.matrixEventID else {
            model.notice = "This message isn’t available."
            return
        }
        let source = AppointmentSource(chatID: model.chatID, title: model.title, messageID: eventID)
        if calendarHandoffs.draftAppointment?(text, source) != true {
            model.notice = "Calendar isn’t available right now."
        }
    }

    /// Only the title the person writes and a link to this chat go to Tasks. The message's words aren't
    /// copied (decision 4).
    private func draft(for message: ChatMessage) -> TaskDraft {
        let who = message.isOwn ? "You" : messages.people.name(ofMatrixID: message.sender)
        let when = message.time.formatted(date: .abbreviated, time: .shortened)
        return TaskDraft(
            title: "",
            source: TaskSource(module: .messages, itemID: model.chatID, title: model.title, detail: "\(who) · \(when)")
        )
    }

    private func personSheet(_ shown: ShownPerson) -> some View {
        ChatPersonCard(id: shown.id, messages: messages, chat: model, onBlocked: onGone)
    }

    /// The group members whose names and photos are needed.
    private var otherSenders: Set<String> {
        var ids = Set(model.messages.lazy.filter { !$0.isOwn }.map(\.sender))
        ids.formUnion(model.messages.lazy.compactMap(\.savedBy))
        return ids
    }

    /// A chat with one person goes by their profile's name once it's known.
    private var chatTitle: String {
        guard !model.isGroup, let person = model.otherPerson else { return model.title }
        return messages.people.profile(ofMatrixID: person)?.name ?? model.title
    }

    /// A follower's way to the owner: their private chat, which then shows in the list.
    private func messageOwner() {
        guard let owner = model.channelOwner else { return }
        Task {
            if await messages.startChat(with: MessagesUsername.display(owner)) != nil { onGone() }
            else { model.notice = messages.notice; messages.notice = nil }
        }
    }

    private var chatHeader: some View {
        ChatHeaderRow {
            HeaderButton(model.isManaged ? "Back to group" : "Back to Messages", systemImage: "chevron.left", action: onGone)
        } title: {
            chatIdentity
        } actions: {
            HStack(spacing: Space.s2) { chatActions }
        }
    }

    @ViewBuilder private var chatActions: some View {
        if model.offersVoiceCall {
            HeaderButton("Voice call", systemImage: "phone") {
                guard let startVoiceCall else { model.notice = "Calls aren’t available right now."; return }
                startVoiceCall(model.chatID)
            }
        }
        if let access = model.channelAccess, access.canInvite, !model.isManaged {
            HeaderButton("Invite followers", systemImage: "person.badge.plus") { invitingToChannel = true }
        }
        if model.isManaged {
            HeaderButton("Search this chat", systemImage: "magnifyingglass") { searching = true }
            if ChannelPinLocation(count: model.pins.count) == .header {
                HeaderButton("Pins", systemImage: "pin") { showingPins = true }
            }
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Threads", systemImage: "bubble.left.and.bubble.right") {
                    threadSheet = ThreadDestination(root: nil)
                }
                if model.threadRoot == nil && model.channelAccess == nil {
                    Button("Open-once photo or video", systemImage: "timer") { showingOncePhotos = true }
                }
                if ChannelPinLocation(count: model.pins.count) == .menu {
                    Button("Pins", systemImage: "pin") { showingPins = true }
                }
            }
            .sheet(isPresented: $searching) {
                MessageSearchView(model: messages, room: model.chatID) { _ in searching = false }
            }
        } else { chatMenu }
    }

    @ViewBuilder private var chatIdentity: some View {
        if !model.isGroup, let person = model.otherPerson, MessagesPeople.handle(of: person) != nil {
            Button { showingPerson = ShownPerson(id: person) } label: {
                chatName
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("\(chatTitle), view profile")
        } else if model.isGroup, !model.isManaged {
            Button { showingInfo = true } label: {
                chatName
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("\(chatTitle), \(model.channelAccess != nil ? "channel" : "group") info")
        } else {
            chatName
        }
    }

    private var chatName: some View {
        PageBarTitle(chatTitle, detail: model.channelAccess != nil ? ChannelLabels.followers(model.channelFollowers)
            : model.disappearing == .off ? messages.managedDetails[model.chatID]
            : model.disappearing == .afterViewing ? "Messages disappear once read" : "Messages disappear \(model.disappearing.timeWords)")
    }

    private var chatMenu: some View {
        HeaderMenu("Chat settings", systemImage: "ellipsis") {
            if model.threadRoot == nil && model.channelAccess == nil {
                Button("Open-once photo or video", systemImage: "timer") { showingOncePhotos = true }
            }
            Button("Disappearing messages", systemImage: "timer") { showingTimer = true }
            if model.channelAccess != nil {
                if model.channelOwner != nil { Button("Message owner privately") { messageOwner() } }
                Button("Channel details") { channelDetails = true }
            }
            if let person = model.otherPerson {
                Button("Report \(MessagesUsername.display(person))", systemImage: "flag") {
                    reportingChat = true
                }
                Button("Block \(MessagesUsername.display(person))", systemImage: "hand.raised", role: .destructive) {
                    confirmingBlock = true
                }
            }
            if !model.pins.isEmpty {
                Button("Pinned messages (\(model.pins.count))", systemImage: "pin") {
                    showingPins = true
                }
            }
            if model.isGroup {
                Button("Name and photo", systemImage: "pencil") { editingGroup = true }
            }
            Button(model.isGroup ? "Leave group" : "Leave chat", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                confirmingLeave = true
            }
        }
    }

    private var camera: Bool {
        #if os(iOS)
        CameraPicker.isAvailable
        #else
        false
        #endif
    }

    private func startOnceCapture() {
        #if DEBUG && targetEnvironment(simulator)
        if messages.isPicture, let data = DebugSampleAssets.picture(MessagePicture.scene) {
            composeOnce = .photo(data: data)
            return
        }
        #endif
        #if os(iOS)
        if CameraPicker.isAvailable {
            showingCameraForCompose = true
            showingCamera = true
            return
        }
        #endif
        showingOncePhotos = true
    }

    private var editComposer: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Edit message").font(Typeface.caption)
            TextField("Message", text: $model.editDraft, prompt: .prompt("Message"), axis: .vertical)
                .font(Typeface.body)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .raisedField()
                .focused($writing)
                .onAppear { writing = true }
            HStack(spacing: Space.s3) {
                HeaderPill("Cancel") { model.cancelEdit() }
                Spacer(minLength: 0)
                if model.savingEdit {
                    ProgressView("Saving changes…")
                } else {
                    if model.editFailed { Text("Couldn’t save changes.").font(Typeface.caption) }
                    HeaderPill(model.editFailed ? "Try again" : "Save changes", isProminent: true) {
                        Task { await model.saveEdit() }
                    }
                    .disabled(model.editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .font(Typeface.callout)
        }
        .disabled(model.savingEdit)
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s4)
    }

    @ViewBuilder private var composerControls: some View {
        if writing {
            let offered = messages.groupCommands?(model.chatID) ?? []
            let commands = model.isManaged ? ComposerSlashCommand.suggestions(for: model.draft).filter(offered.contains) : []
            if !commands.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(commands) { command in
                            HeaderPill(command.rawValue) { openCommand(command, words: "") }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                }
                .scrollClipDisabled()
                .padding(.top, Space.s2)
            }
        }
        ComposerStrip(model: model, busy: composerBusy)
        composer
    }

    private var composerBusy: Bool {
        importing || sendingPicks != nil || askingDraft != nil || model.delivery.active != nil
    }

    private func openCommand(_ command: ComposerSlashCommand, words: String) {
        guard !openingCommand else { return }
        guard model.isManaged, let open = messages.openGroupCommand else {
            model.notice = "That command isn’t available here."
            return
        }
        let typed = model.draft
        openingCommand = true
        Task {
            let problem = await open(model.chatID, command, words)
            openingCommand = false
            // What was typed stays when it couldn't be used.
            if let problem { model.notice = problem } else if model.draft == typed { model.draft = "" }
        }
    }

    private func requestSend() {
        guard !composerBusy else { return }
        if let command = ChannelCommand.parse(model.draft) {
            guard model.isManaged else { return }
            model.draft = ""
            let room = model.chatID
            Task { await messages.setRoomMuted(room, muted: command == .mute) }
        } else if let slash = ComposerSlashCommand.parse(model.draft) {
            openCommand(slash, words: slash.arguments(in: model.draft))
        } else if model.delivery.sendableItems.isEmpty {
            confirmSend()
        } else {
            reviewing = true
        }
    }

    private func confirmSend() {
        guard sendingPicks == nil else { return }
        // Your own notes can't be opened by anyone else until they're shared, so ask first. Only
        // Reader notes can be shared; a task or a file is mentioned as it is. Each note is asked about once.
        var seen = Set<UUID>()
        let things = picked.filter { pick in
            guard case .item(.reader, .note, let id, _) = pick.mention, model.draft.contains(pick.shown),
                  pendingShares[id] == nil else { return false }
            return seen.insert(id).inserted
        }
        if !things.isEmpty, mentionSharing != nil, model.channelAccess == nil {
            guard askingDraft == nil else { return }
            let draft = model.draft
            let picksAtSend = picked
            askingDraft = draft
            askingPicks = picksAtSend
            Task {
                guard let people = await model.joinedUsernames() else {
                    askingDraft = nil
                    model.notice = "Couldn't tell who's in this chat. Nothing was shared or sent."
                    return
                }
                guard model.draft == draft, picked == picksAtSend else {
                    askingDraft = nil
                    return
                }
                guard !people.isEmpty else {
                    // Nobody has joined yet, so there's no one to share with: the mention goes as it is.
                    askingDraft = nil
                    sendDraft(sharing: nil)
                    return
                }
                askingPeople = people
                askingAccess = things
            }
        } else {
            sendDraft(sharing: nil)
        }
    }

    private func cancelVoice() {
        voiceStart?.cancel()
        voiceStart = nil
        voiceHeld = false
        voiceOffset = 0
        showingVoiceRecorder = false
        voiceRecorder.cancel()
    }

    private func sendVoice(_ url: URL, _ duration: TimeInterval, _ waveform: [Double]) {
        cancelVoice()
        let reply = model.replyingTo?.matrixEventID
        Task { await model.sendRecording(url, duration: duration, waveform: waveform, reply: reply) }
    }

    private func voiceGesture(_ offset: CGSize, ended: Bool) {
        if !showingVoiceRecorder {
            guard !ended else { return }
            voiceHeld = true
            showingVoiceRecorder = true
            voiceStart = Task { await voiceRecorder.start() }
        }
        guard voiceHeld else { return }
        voiceOffset = offset.width
        if VoiceMessageMath.shouldLock(verticalTranslation: offset.height) { voiceRecorder.lock() }
        guard ended else { return }
        voiceHeld = false
        voiceOffset = 0
        switch voiceRecorder.release(horizontalTranslation: offset.width) {
        case .dismiss: cancelVoice()
        case .keepOpen: break
        case .send(let url, let duration, let waveform): sendVoice(url, duration, waveform)
        }
    }

    private var voiceHandler: ((VoiceInput) -> Void)? {
        guard model.channelAccess?.canPost != false else { return nil }
        return { input in
            switch input {
            case .drag(let offset): voiceGesture(offset, ended: false)
            case .lift(let offset): voiceGesture(offset, ended: true)
            case .handsFree:
                voiceGesture(.zero, ended: false)
                voiceRecorder.lock()
                voiceGesture(.zero, ended: true)
            }
        }
    }

    /// What the Add sheet offers under the photos.
    var attachRows: [AttachRow] {
        var rows: [AttachRow] = []
        rows.append(AttachRow(.camera) {
            guard camera else { model.notice = "Camera isn’t available on this device."; return }
            showingCameraForCompose = false
            showingCamera = true
        })
        rows.append(AttachRow(.files) { showingFiles = true })
        rows.append(AttachRow(.reader) {
            guard messages.readerAttachments != nil else { model.notice = "Reader isn’t available right now."; return }
            showingReader = true
        })
        if mentionSharing != nil || messages.userID != nil {
            // The @ list under the field finds them, and asks before sharing one that's private.
            rows.append(AttachRow("Task list", systemImage: "checklist", tint: .teal) {
                guard mentionSharing != nil else { model.notice = "Tasks aren’t available right now."; return }
                model.draft += model.draft.isEmpty || model.draft.hasSuffix(" ") ? "@" : " @"
                writing = true
            })
        }
        rows.append(AttachRow("Event", systemImage: "calendar", tint: .gold) { showingEvents = true })
        return rows
    }

    var offersAttachmentReview: Bool {
        model.delivery.active == nil && !model.delivery.sendableItems.isEmpty &&
            !(model.isManaged && ChannelCommand.parse(model.draft) != nil)
    }

    private var composerInput: ChatComposer {
        ChatComposer(
            draft: $model.draft, writing: $writing,
            busy: model.sendingPhoto || model.sendingVideo,
            promptText: presentation.prompt(title: chatTitle),
            onAdd: { showingPhotos = true },
            hasAttachments: offersAttachmentReview,
            onQuickCamera: model.delivery.items.isEmpty && presentation.quickCamera && model.channelAccess == nil ? { startOnceCapture() } : nil,
            onSend: requestSend,
            onDraftChanged: {
                // A pick whose words were deleted is forgotten, so typing them again by hand sends plain text.
                if sendingPicks == nil { picked.removeAll { !model.draft.contains($0.shown) } }
                Task { await model.draftChanged() }
            },
            onVoice: voiceHandler
        )
    }

    private var composer: some View {
        composerInput
        .disabled(composerBusy)
        .picksFiles(isPresented: $showingFiles, types: [.data], multiple: true) { urls in
            importing = true
            Task {
                defer { importing = false }
                for url in urls { await model.attachFile(url) }
            }
        }
        .sheet(isPresented: $showingEvents) {
            ChatEventPicker(events: eventChoices()) { event in
                showingEvents = false
                if !event.attach(to: model.delivery) {
                    model.notice = model.delivery.storageError ?? "Couldn’t attach the event."
                }
            }
        }
        .sheet(isPresented: $showingReader) {
            if let source = messages.readerAttachments {
                ReaderFileSheet("Send from Reader", action: "Add", source: source, tooLarge: "Chats take files up to 64 MB",
                                fits: { $0.fits(in: ReaderAttachment.largest) }) { item in
                    let data = try await source.mailAttachment(item, maxBytes: ReaderAttachment.largest)
                    try Task.checkCancellation()
                    guard model.delivery.add(name: item.filename, data: data, kind: .file(item.mimeType)) != nil else {
                        throw ReaderAttachmentError.missing
                    }
                }
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: {
            if approved { approved = false; confirmSend() }
        }) {
            ComposerReview(title: chatTitle, text: model.draft, items: model.delivery.sendableItems, store: model.delivery.store) { approved = true }
        }
        .sheet(isPresented: accessQuestion) { mentionAccessSheet }
    }

    private var mentionAccessSheet: MentionAccessSheet {
        MentionAccessSheet(
            who: askingPeople.map { "@\($0)" }.formatted(.list(type: .and)),
            // The names as in the message, so two notes with one title read "Notes" and "Notes · 2".
            titles: askingAccess.map { String($0.shown.dropFirst(2).dropLast()) }
        ) { choice in
            switch choice {
            case .share(let role): sendDraft(sharing: role)
            case .mentionOnly: sendDraft(sharing: nil)
            case .cancel:
                askingAccess = []
                askingDraft = nil
                askingPicks = []
            }
        }
    }
}

extension ChatView {
    /// If asked, first shares the mentioned notes with the people who've joined here. Only when every one is
    /// shared, and the draft hasn't changed meanwhile, does the message go, then each note's card, which is
    /// how they open it. A shared note is remembered with its card until the card is sent, so trying again
    /// never shares it twice; its mention goes as its title in quotes, since the private note has moved.
    func sendDraft(sharing role: SharedRole?) {
        guard sendingPicks == nil else { return }
        let picks = picked
        let things = askingAccess
        let named = askingPeople
        let draftAtStart = askingDraft ?? model.draft
        askingAccess = []
        askingPeople = []
        askingDraft = nil
        let picksAtSend = askingPicks
        askingPicks = []
        guard model.draft == draftAtStart, role == nil || picked == picksAtSend else {
            model.notice = "The message changed after you pressed Send, so nothing was shared or sent."
            return
        }
        let files = model.delivery.sendableItems.map(\.id)
        let reply = model.replyingTo?.id
        sendingPicks = picks
        Task {
            defer {
                sendingPicks = nil
                // A pick whose words went while this ran is forgotten now, so it can't come back later.
                picked.removeAll { !model.draft.contains($0.shown) }
            }
            if let role, let mentionSharing {
                // Shared only with exactly the people the sheet named.
                guard let people = await model.joinedUsernames(), !people.isEmpty, Set(people) == Set(named) else {
                    model.notice = "Who's in this chat changed, so nothing was shared or sent. Press Send again."
                    return
                }
                var done: [String] = []
                for (index, thing) in things.enumerated() {
                    guard case .item(_, _, let id, _) = thing.mention, pendingShares[id] == nil else { continue }
                    // Checked again before each note, so someone who left meanwhile gets nothing more.
                    guard let now = await model.joinedUsernames(), Set(now) == Set(named) else {
                        model.notice = "Who's in this chat changed while sharing, so the rest wasn't shared and nothing was sent."
                        return
                    }
                    // And the message: a note taken out of it meanwhile isn't shared.
                    guard model.draft == draftAtStart, picked == picks else {
                        model.notice = "The message changed while sharing, so the rest wasn't shared and nothing was sent."
                        return
                    }
                    guard let card = await mentionSharing.share(thing.mention, people, role) else {
                        let left = things.dropFirst(index + 1).map { "“\($0.mention.shown)”" }
                        var words = done.isEmpty ? "" : "Shared \(done.formatted(.list(type: .and))). "
                        words += "Couldn't share “\(thing.mention.shown)”. "
                        if !left.isEmpty { words += "Not tried: \(left.formatted(.list(type: .and))). " }
                        model.notice = words + "The message wasn't sent; press Send to try again."
                        return
                    }
                    pendingShares[id] = card
                    done.append("“\(thing.mention.shown)”")
                }
            }
            guard model.draft == draftAtStart else {
                model.notice = "The message changed while sharing, so it wasn't sent. Press Send again."
                return
            }
            let shared = picks.filter { pick in
                if case .item(_, _, let id, _) = pick.mention { return pendingShares[id] != nil }
                return false
            }
            let linked = picks.filter { pick in !shared.contains(where: { $0.shown == pick.shown }) }
            if draftAtStart.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await model.sendAttachments(files, reply: reply)
                return
            }
            let sent = await model.send(prepare: { text in
                var words = text
                for pick in shared { words = words.replacingOccurrences(of: pick.shown, with: "“\(pick.mention.shown)”") }
                return MentionText.expand(words, picked: linked)
            })
            if !sent { picked = picks }
            guard sent else { return }
            // Only the cards of notes this message mentions. A card that fails stays, and goes with the next
            // message that mentions its note.
            var sentIDs = Set<UUID>()
            for pick in shared {
                guard case .item(_, _, let id, _) = pick.mention, sentIDs.insert(id).inserted,
                      let card = pendingShares[id] else { continue }
                // The note's gone from your library now, so a card that fails gets its own retry button.
                switch await model.sendShareCard(card) {
                case .sent: break
                case .failed: unsentCards[id] = (pick.mention.shown, card, false)
                case .unknown: unsentCards[id] = (pick.mention.shown, card, true)
                }
                pendingShares[id] = nil
            }
            await model.sendAttachments(files, reply: reply)
        }
    }

    var accessQuestion: Binding<Bool> {
        Binding(get: { !askingAccess.isEmpty }, set: { if !$0, !askingAccess.isEmpty { askingAccess = []; askingDraft = nil } })
    }
}

/// The attachment menu, message field and send/camera button at the bottom of a chat.
struct ChatComposer: View {
    @Binding var draft: String
    var writing: FocusState<Bool>.Binding
    let busy: Bool
    var promptText = "Message"
    /// Opens the Add sheet, with photos, the camera, files and the Reader.
    let onAdd: () -> Void
    let hasAttachments: Bool
    var onQuickCamera: (() -> Void)? = nil
    let onSend: () -> Void
    let onDraftChanged: () -> Void
    var onVoice: ((VoiceInput) -> Void)? = nil

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let theme = Theme.current
        ComposerBar(canSend: hasAttachments || !empty, onSend: onSend, onCamera: onQuickCamera, onVoice: onVoice, review: hasAttachments) {
            Button(action: onAdd) { ComposerBar<EmptyView, EmptyView>.attachGlyph(busy: busy) }
                .buttonStyle(SoftPress())
                .disabled(busy)
                .accessibilityLabel(busy ? "Sending a photo or video" : "Add photos, videos or files")
        } field: {
            TextField(promptText, text: $draft, prompt: placeholder(promptText), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1...6)
                .focused(writing)
                .onChange(of: draft) { onDraftChanged() }
                .onSubmit(onSend)
        }
    }
}

enum VoiceInput {
    case drag(CGSize)
    case lift(CGSize)
    case handsFree
}

/// The composer's three surfaces, with slots for the system attachment menu and text field.
struct ComposerBar<Attach: View, Field: View>: View {
    let canSend: Bool
    let onSend: () -> Void
    var onCamera: (() -> Void)? = nil
    var onVoice: ((VoiceInput) -> Void)? = nil
    var review = false
    @ViewBuilder let attach: Attach
    @ViewBuilder let field: Field

    var body: some View {
        let theme = Theme.current
        HStack(alignment: .bottom, spacing: Space.s2) {
            attach
            field
                .frame(maxWidth: .infinity, alignment: .leading)
                .raisedField()
            if review {
                // As tall as a one-line field, so the two are centred on each other.
                HeaderPill("Review", isProminent: true, action: onSend)
                    .frame(minHeight: Space.s7)
            } else if !canSend, onCamera != nil || onVoice != nil {
                HStack(spacing: Space.s2) {
                    if let onCamera {
                        Button(action: onCamera) {
                            Image(systemName: "camera")
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedIcon()
                                .frame(width: Space.s7, height: Space.s7)
                                .neumorphic(.raised, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityLabel("Take open-once photo or video")
                    }
                    if let onVoice {
                        Group {
                            Image(systemName: "mic")
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedIcon()
                                .frame(width: Space.s7, height: Space.s7)
                                .neumorphic(.raised, in: Circle())
                                .contentShape(Circle())
                        }
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { onVoice(.drag($0.translation)) }
                            .onEnded { onVoice(.lift($0.translation)) })
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onVoice(.handsFree) }
                        .accessibilityLabel("Record voice message")
                    }
                }
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(Typeface.callout.weight(.bold))
                        .foregroundStyle(canSend ? theme.accentOn.color : theme.textTertiary.color)
                        .fixedIcon()
                        .frame(width: Space.s7, height: Space.s7)
                        .background {
                            if canSend {
                                Circle().fill(theme.accent.color)
                            } else {
                                Circle().fill(theme.highlight.color)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(SoftPress())
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s3)
    }

    /// The single attach button's face.
    static func attachGlyph(busy: Bool) -> some View {
        let theme = Theme.current
        return Image(systemName: busy ? "hourglass" : "plus")
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(theme.textPrimary.color)
            .fixedIcon()
            .frame(width: Space.s7, height: Space.s7)
            .neumorphic(.raised, in: Circle())
            .contentShape(Circle())
    }
}

/// Said once at the top of every chat, because it's literally true: the server only relays ciphertext.
/// The name sits in the middle of the room left between Back and the buttons.
struct ChatHeaderRow<Back: View, Title: View, Actions: View>: View {
    @ViewBuilder let back: Back
    @ViewBuilder let title: Title
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: Space.s2) {
            back
            title.frame(maxWidth: .infinity)
            actions
        }
    }
}

/// Dims the screen and holds a panel against its bottom edge.
struct BottomDock<Panel: View>: View {
    @ViewBuilder let panel: Panel

    var body: some View {
        ZStack(alignment: .bottom) {
            PhotoOverlay.topFade.color.ignoresSafeArea()
                .accessibilityHidden(true)
            panel
        }
    }
}

private struct EncryptionNote: View {
    let isGroup: Bool

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s2) {
            Label("End-to-end encrypted", systemImage: "lock")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.vertical, Space.s1)
                .accessibilityHint("Messages and photos are encrypted. The server can see who you talk to and when, but not what you send.")
            if isGroup {
                Text(GroupLabels.notEncrypted)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// A one-to-one chat that someone else has been added to. Said plainly, because what you send reaches them.
private struct ExtraPeopleNote: View {
    let people: [String]
    let with: String?

    var body: some View {
        let theme = Theme.current
        let names = people.map(MessagesUsername.display).formatted(.list(type: .and))
        let fresh = with.map { " To talk to \(MessagesUsername.display($0)) alone, start a new chat with them." } ?? ""
        Label("\(names) \(people.count == 1 ? "is" : "are") also in this chat. Anything you send here reaches them too.\(fresh)", systemImage: "person.2.badge.plus")
            .font(Typeface.caption)
            .foregroundStyle(theme.danger.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.bottom, Space.s2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Who turned disappearing messages on, and what that can't do. The header says how long they last.
private struct DisappearingNote: View {
    let changedBy: String

    var body: some View {
        let theme = Theme.current
        Label("\(changedBy) turned on disappearing messages. They can't stop a screenshot.", systemImage: "timer")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.bottom, Space.s2)
    }
}

/// What the next message answers, above the box, with a way to stop replying.
private struct ReplyBar: View {
    let message: ChatMessage
    let onCancel: () -> Void

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(message.isOwn ? "Replying to yourself" : "Replying to \(MessagesUsername.display(message.sender))")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.accent.color)
                Text(MentionText.plain(message.body))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(theme.textTertiary.color)
            }
            .buttonStyle(TextPress())
            .accessibilityLabel("Stop replying")
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }
}

struct Bubble: View {
    let message: ChatMessage
    let model: ChatModel
    private var senderInsideBubble: Bool {
        quotesInside && ChatPresentation(managed: model.isManaged, thread: model.threadRoot != nil).inlineSender
    }

    let showsSender: Bool
    /// The sender's profile name, or their handle.
    var senderName: String = ""
    /// Shown beside a group member's name once their profile has a photo.
    var senderPhoto: Data? = nil
    /// Opens the sender's profile, in groups.
    var onOpenSender: (() -> Void)? = nil
    let showsSeen: Bool
    var joinsPrevious = false
    var joinsNext = false
    /// The last message in the chat. The rest carry their time in the hold menu.
    var isNewest = false
    let onRetry: () -> Void
    let onOpenPhoto: () -> Void
    let onReply: () -> Void
    var onThread: (() -> Void)? = nil
    let onDelete: () -> Void
    var onAddToTasks: (() -> Void)? = nil
    var onAddToCalendar: (() -> Void)? = nil
    var onAskTotality: (() -> Void)? = nil
    /// Whether this account's message keys are backed up here, which decides what a locked message offers.
    var keys: MessageKeys = .checking
    var onRestore: (() -> Void)? = nil
    var resolveName: ((String) -> String)? = nil
    @Environment(\.photoCopySaver) private var photoCopySaver
    @State private var remindDraft: RemindMeDraft?
    @State private var pickingEmoji = false
    @State private var selectingText = false
    @Environment(\.isOffline) private var isOffline

    var body: some View {
        let theme = Theme.current
        if case .onceNotice(let noticeKind) = message.kind {
            let actor = message.isOwn ? "you" : (senderName.isEmpty ? MessagesUsername.display(message.sender) : senderName)
            let targetName: String = switch noticeKind {
            case .screenshot, .beforeYouJoined: ""
            case .saved(_, let targetSender): resolveName?(targetSender) ?? MessagesUsername.display(targetSender)
            }
            OnceNoticeRow(message: message, kind: noticeKind, actorName: actor, targetName: targetName)
        } else {
        VStack(alignment: message.isOwn ? .trailing : .leading, spacing: Space.s1) {
            if showsSender && !senderInsideBubble {
                let name = senderName.isEmpty ? MessagesUsername.display(message.sender) : senderName
                let label = HStack(spacing: Space.s1) {
                    if onOpenSender != nil {
                        PersonFace(photo: senderPhoto, name: name, diameter: Space.s5)
                    }
                    Text(name)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if let onOpenSender {
                    Button(action: onOpenSender) { label }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(name), view profile")
                } else {
                    label
                }
            }
            if showsOfflineHint {
                Label("Sends when you’re online", systemImage: "clock")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                if let reply = message.replyTo, !quotesInside {
                    QuotedReply(reply: reply, isOnAccent: false)
                }
                content
            }
            .contextMenu { menu }
            .gesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .local)
                    .onEnded { value in
                        guard model.threadRoot == nil, model.editingEvent == nil, message.canReply,
                              message.kind != .deleted,
                              value.startLocation.x > 24,
                              value.translation.width > 56,
                              abs(value.translation.height) < 40 else { return }
                        Haptics.play(.toggle)
                        onReply()
                    }
            )
            .sheet(item: $remindDraft) { draft in
                RemindMeSheet(draft: draft) { remindDraft = nil }
            }
            .sheet(isPresented: $pickingEmoji) {
                EmojiReactionPicker { emoji in
                    pickingEmoji = false
                    Task { await model.toggleReaction(emoji, on: message) }
                } onClose: { pickingEmoji = false }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $selectingText) {
                if let selectable = message.copyableText {
                    SelectableMessageSheet(text: selectable) { selectingText = false }
                        .presentationDetents([.medium, .large])
                }
            }
            .onTapGesture(count: 2) { heart() }
            .accessibilityAction(named: "Heart") { heart() }
            if !message.decrypted {
                Text(LockedMessage.note(isOwn: message.isOwn))
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textTertiary.color)
                    .multilineTextAlignment(message.isOwn ? .trailing : .leading)
                if LockedMessage.offersRestore(isOwn: message.isOwn, keys: keys), let onRestore {
                    Button(LockedMessage.restoreLabel, action: onRestore)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.accent.color)
                        .buttonStyle(.plain)
                }
            }
            // The header says how long messages last, so only one about to go says so itself.
            if let marker = model.marker(for: message), model.goesSoon(message) {
                Label(marker, systemImage: "timer")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(marker)
            }
            if !message.reactions.isEmpty {
                Reactions(reactions: message.reactions) { key in
                    Task { await model.toggleReaction(key, on: message) }
                }
            }
            if hasStatus || (message.isEdited && !quotesInside) {
                HStack(spacing: Space.s1) {
                    // Words say it beside themselves.
                    if message.isEdited, !quotesInside {
                        Text(hasStatus ? "Edited ·" : "Edited").font(Typeface.micro).foregroundStyle(theme.textSecondary.color)
                    }
                    status
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .padding(message.isOwn ? .leading : .trailing, Space.s8)
        .frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
        }
    }

    /// Plain words hold what they answer and their "edited" inside the bubble. A card or photo has them outside.
    private var quotesInside: Bool {
        message.kind == .text && message.decrypted && message.attachmentName == nil && SharedContentLink.parse(message.body) == nil
    }

    private var textShape: UnevenRoundedRectangle {
        let top = joinsPrevious ? Radius.sm : Radius.card
        let bottom = joinsNext ? Radius.sm : Radius.card
        return UnevenRoundedRectangle(
            topLeadingRadius: message.isOwn ? Radius.card : top,
            bottomLeadingRadius: message.isOwn ? Radius.card : bottom,
            bottomTrailingRadius: message.isOwn ? bottom : Radius.card,
            topTrailingRadius: message.isOwn ? top : Radius.card,
            style: .continuous
        )
    }

    @ViewBuilder private var content: some View {
        let theme = Theme.current
        switch message.kind {
        case .onceNotice:
            EmptyView()
        case .photo where message.viewOnce, .video where message.viewOnce:
            let saverName = message.savedBy.map { resolveName?($0) ?? MessagesUsername.display($0) } ?? ""
            OnceBubbleView(
                message: message,
                model: model,
                saverName: saverName,
                onOpen: onOpenPhoto,
                onRetry: onRetry,
                onUnsave: { Task { await model.unsaveOnce(message) } },
                onDoubleTap: heart
            )
        case .photo:
            PhotoBubble(message: message, model: model, onOpen: onOpenPhoto, onDoubleTap: heart)
        case .video:
            VideoBubble(message: message, model: model, onOpen: onOpenPhoto, onDoubleTap: heart)
        case .deleted:
            Text("Message deleted")
                .font(Typeface.caption)
                .italic()
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, Space.s3)
                .padding(.vertical, Space.s2)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
        case .text where message.attachmentName != nil:
            if VoiceAttachmentMeta.isVoiceFilename(message.attachmentName),
               let meta = message.attachmentName.flatMap(VoiceAttachmentMeta.parse) {
                VoiceMessageBubble(
                    id: message.matrixEventID ?? message.id,
                    room: model.chatID,
                    title: senderName.isEmpty ? model.title : senderName,
                    duration: meta.duration,
                    waveform: meta.waveform,
                    isOwn: message.isOwn,
                    resolveAudio: { await model.downloadVoice(message) }
                )
            } else {
                ReceivedFile(model: model, message: message)
            }
        case .text where message.decrypted && SharedContentLink.parse(message.body) != nil:
            if let shared = SharedContentLink.parse(message.body) {
                SharedContentBubble(shared: shared, hooks: model.sharedContent)
            }
        case .text:
            let isAccent = message.isOwn && message.decrypted
            let ink = isAccent ? theme.accentOn.color : message.decrypted ? theme.textPrimary.color : theme.textSecondary.color
            let words = Text(message.decrypted ? MentionText.attributed(message.body, linking: MessageLinks.linked) : AttributedString(LockedMessage.placeholder(isOwn: message.isOwn)))
                .font(message.decrypted ? Typeface.tileRow : Typeface.caption)
            let edited = Text(message.isEdited && message.decrypted ? "  edited" : "").font(Typeface.micro)
                .foregroundStyle(isAccent ? theme.accentOn.color : theme.textSecondary.color)
            let text = VStack(alignment: .leading, spacing: Space.s1) {
                if showsSender, senderInsideBubble {
                    Button { onOpenSender?() } label: {
                        Text(senderName.split(separator: " ").first.map(String.init) ?? MessagesUsername.display(message.sender))
                            .font(Typeface.caption.weight(.semibold)).foregroundStyle(ink)
                    }.buttonStyle(.plain)
                }
                if let reply = message.replyTo, quotesInside { QuotedReply(reply: reply, isOnAccent: isAccent) }
                Text("\(words)\(edited)")
                    .italic(!message.decrypted)
                    .foregroundStyle(ink)
                    .tint(ink)
            }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            if isAccent {
                text.background(theme.accent.color, in: textShape)
            } else {
                text.neumorphic(.raised, in: textShape)
            }
        }
    }

    /// A double tap puts a heart on the message, or takes yours off again.
    private func heart() {
        guard ChatScroll.canHeart(message) else { return }
        Task { await model.toggleReaction(QuickReactions.heart, on: message) }
    }

    @ViewBuilder private var menu: some View {
        Section(message.time.formatted(date: .abbreviated, time: .shortened)) { reactionChoices }
        if model.isManaged, let onOpenSender, !message.isOwn {
            Button("View \(senderName)’s profile", systemImage: "person", action: onOpenSender)
        }
        if let marker = model.marker(for: message) { Label(marker, systemImage: "timer") }
        actions
    }

    @ViewBuilder private var reactionChoices: some View {
        if model.channelAccess?.canReact != false && message.kind != .deleted && message.decrypted && message.state == .sent {
            ControlGroup {
                ForEach(QuickReactions.all, id: \.self) { key in
                    Button(key) { Task { await model.toggleReaction(key, on: message) } }
                }
                Button { pickingEmoji = true } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("More emoji")
            }
            .controlGroupStyle(.compactMenu)
        }
    }

    @ViewBuilder private var actions: some View {
        if let onThread {
            Button("Reply in thread", systemImage: "bubble.left.and.bubble.right", action: onThread)
        }
        if model.canManagePins, message.canPin {
            let pinned = model.isPinned(message)
            Button(pinned ? "Unpin" : "Pin message", systemImage: pinned ? "pin.slash" : "pin") {
                Task { await model.setPin(message, pinned: !pinned) }
            }
            .disabled(model.updatingPin || model.pinsLoading)
        }
        if let onAskTotality {
            Button("Ask Totality", systemImage: "sparkles", action: onAskTotality)
        }
        if let onAddToTasks {
            Button("Add to Tasks", systemImage: "checkmark.circle", action: onAddToTasks)
        }
        if message.decrypted, message.kind != .deleted, !message.viewOnce {
            Button("Remind me", systemImage: "bell") {
                let words = MentionText.plain(message.body) { resolveName?($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
                remindDraft = RemindMeDraft(
                    target: NotificationTarget(module: .messages, kind: "chat", item: model.chatID, event: message.matrixEventID, thread: model.threadRoot),
                    title: words.isEmpty ? (message.attachmentName ?? "Message") : String(words.prefix(80)),
                    source: "Messages · " + (message.isOwn ? model.title : (senderName.isEmpty ? model.title : senderName))
                )
            }
        }
        if let onAddToCalendar {
            Button("Add to Calendar", systemImage: "calendar.badge.plus", action: onAddToCalendar)
        }
        if model.threadRoot == nil && model.editingEvent == nil && message.canReply && message.kind != .deleted {
            Button("Reply", systemImage: "arrowshape.turn.up.left", action: onReply)
        }
        if let text = message.copyableText {
            Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(text) }
            Button("Select text", systemImage: "selection.pin.in.out") { selectingText = true }
        }
        if let photoCopySaver, model.canSavePhotoCopy(message) {
            let state = model.photoCopyStates[message.id]
            Button(state == .saved ? "Saved to Totality Photos" : "Save to Totality Photos", systemImage: "arrow.down.to.line") {
                Task { await model.savePhotoCopy(message, using: photoCopySaver, report: true) }
            }
            .disabled(state == .saving || state == .saved)
        }
        if model.editingEvent == nil && model.canEdit(message) {
            Button("Edit", systemImage: "pencil") { model.beginEdit(message) }
        }
        if message.canDelete {
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    private var showsOfflineHint: Bool {
        #if DEBUG
        // The picture demonstrates both states. A real pending message never carries a receipt.
        if message.sampleOfflineHint { return true }
        #endif
        return message.state == .sending && isOffline
    }

    /// Whether `status` shows anything beside "Edited".
    private var hasStatus: Bool {
        if message.viewOnce && !message.isSavedOnce { return false }
        if case .sent = message.state { return showsSeen || message.isOwn && isNewest }
        return true
    }

    @ViewBuilder private var status: some View {
        let theme = Theme.current
        if message.viewOnce && !message.isSavedOnce {
            EmptyView()
        } else {
        switch message.state {
        case .sending:
            // Offline, the line above says it goes later.
            if !isOffline {
                Text("Sending").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        case .failed(let canRetry):
            if canRetry {
                Button(message.encryptionFailed ? "Couldn’t encrypt. Tap to try again" : "Didn’t send. Tap to try again", action: onRetry)
                    .font(Typeface.micro)
                    .foregroundStyle(theme.danger.color)
                    .buttonStyle(TextPress())
            } else {
                Text("Couldn't send")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.danger.color)
            }
        case .sent:
            if showsSeen {
                Text(message.readAt.map { "Read \(MessagesTime.short($0))" } ?? "Read")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            } else if message.isOwn, isNewest {
                Text(MessagesTime.short(message.time))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        }
    }
}

/// The message a reply answers, small, above the reply.
private struct QuotedReply: View {
    let reply: ReplyPreview
    let isOnAccent: Bool

    var body: some View {
        let theme = Theme.current
        let ink = isOnAccent ? theme.accentOn.color : theme.textSecondary.color
        Text(MentionText.plain(reply.text))
            .font(Typeface.caption)
            .foregroundStyle(ink)
            .lineLimit(2)
            .padding(.leading, Space.s2)
            .overlay(alignment: .leading) {
                Capsule().fill(ink.opacity(0.6)).frame(width: Space.s1 / 2)
            }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Replying to: \(MentionText.plain(reply.text))")
    }
}

/// Reactions under a message. Tapping one adds yours or takes it away.
private struct Reactions: View {
    let reactions: [ChatReaction]
    let onTap: (String) -> Void

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s1) {
            ForEach(reactions, id: \.key) { reaction in
                Button { onTap(reaction.key) } label: {
                    HStack(spacing: Space.s1 / 2) {
                        Text(reaction.key)
                        if reaction.count > 1 {
                            Text("\(reaction.count)").font(Typeface.micro).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s1 / 2)
                    .neumorphic(.raised, in: Capsule())
                    .overlay { if reaction.mine { Capsule().strokeBorder(theme.textTertiary.color, lineWidth: Space.hairline) } }
                    .touchTarget(gap: Space.s1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(reaction.key), \(reaction.count)\(reaction.mine ? ", including you" : "")")
            }
        }
    }
}

private extension View {
    /// When a notice changes the viewport, keep the top of the visible messages
    /// fixed for someone reading back. A new chat still opens at the newest row.
    @ViewBuilder func chatAnchor(thread: Bool, atBottom: Bool) -> some View {
        if #available(iOS 18, macOS 15, *) {
            defaultScrollAnchor(thread ? .top : .bottom, for: .initialOffset)
                .defaultScrollAnchor(ChatScroll.sizeAnchor(thread: thread, atBottom: atBottom), for: .sizeChanges)
        } else {
            defaultScrollAnchor(thread ? .top : .bottom)
        }
    }
}

/// Only hold layout flags and identifiers. Never keep the text of a removed pin.
struct ChatTop: Equatable {
    let hasPins: Bool
    let pinFailed: Bool
    let earlier: String?
    let timerBy: String?

    func displayed(atTop: Bool, held: Self?) -> Self {
        atTop ? self : (held ?? self)
    }
}

/// Where a chat's list scrolls to, and when.
enum ChatScroll {
    static let bottom = "chat-bottom"

    static func sizeAnchor(thread: Bool, atBottom: Bool) -> UnitPoint {
        !thread && atBottom ? .bottom : .top
    }

    static func canFollow(searching: Bool, appointment: Bool, unread: Bool) -> Bool {
        !searching && !appointment && !unread
    }

    /// A new message scrolls into view when you were already at the newest one, or it's one you just sent.
    static func follows(atBottom: Bool, newestIsOwn: Bool) -> Bool { atBottom || newestIsOwn }

    /// Only a message that's on the server and opened can take a reaction.
    static func canHeart(_ message: ChatMessage) -> Bool {
        message.state == .sent && message.decrypted && message.kind != .deleted && !message.isOnceNotice && message.canReply
    }
}

/// Whose profile is shown from a chat, by Matrix ID.
struct ShownPerson: Identifiable, Equatable {
    let id: String
}

/// Someone's public profile over a chat, fetched if it isn't saved or is more than a day old.
public struct PersonSheet: View {
    let matrixID: String
    let people: MessagesPeople
    /// Nil in the chat with this person, where there's nowhere further to go.
    let onMessage: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var addingContact: ContactSeed?
    @Environment(\.contactEditor) private var contactEditor

    init(matrixID: String, people: MessagesPeople, onMessage: (() -> Void)?) {
        self.matrixID = matrixID
        self.people = people
        self.onMessage = onMessage
    }

    /// The same card for someone met anywhere else in the app.
    public init(username: String, people: MessagesPeople, onMessage: (() -> Void)?) {
        self.init(matrixID: MessagesPeople.matrixID(of: username), people: people, onMessage: onMessage)
    }

    public var body: some View {
        let username = MessagesPeople.handle(of: matrixID) ?? MessagesUsername.display(matrixID)
        let phase = people.phase(of: username)
        return ScrollView {
            PersonProfileView(
                username: username, phase: phase, onMessage: onMessage,
                onRetry: { Task { await people.reload(username) } }
            )
            Group {
                if contactEditor != nil, let handle = MessagesPeople.handle(of: matrixID),
                   people.lookup?.person(username: handle) == nil {
                    switch phase {
                    case .found(let profile): addContact(name: profile.name, handle: handle)
                    case .missing: addContact(name: handle, handle: handle)
                    default: EmptyView()
                    }
                }
            }
            .padding(.horizontal, Space.s4)
        }
        .sheetHeader("@\(username)", onClose: { dismiss() })
        .halfSheet()
        .task { await people.want(matrixIDs: [matrixID]) }
        .sheet(item: $addingContact) { seed in contactEditor?(seed) }
    }

    private func addContact(name: String, handle: String) -> some View {
        HeaderPill("Add to Contacts", systemImage: "person.badge.plus", expands: true) {
            addingContact = ContactSeed(name: name, username: handle)
        }
    }
}

/// Adds tap targets to plain message text without interpreting it as Markdown.
enum MessageLinks {
    static func linked(_ body: String) -> AttributedString {
        AttributedString(body).linkingAddresses()
    }
}

/// Emoji picker sheet for reacting with any emoji beyond the four quick ones (MSG-11).
private struct EmojiReactionPicker: View {
    let onPick: (String) -> Void
    let onClose: () -> Void
    @State private var custom = ""

    private static let choices: [String] = [
        "👍", "❤️", "😂", "😮", "😢", "🙏", "🔥", "🎉",
        "👏", "💯", "🙌", "😍", "🤔", "👀", "🫡", "✨",
        "🥳", "🤝", "💪", "🚀", "🌿", "⛰️", "☕️", "💡",
    ]

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s4) {
                HStack(spacing: Space.s2) {
                    TextField("Any emoji", text: $custom)
                        .font(Typeface.title)
                        .textFieldStyle(.plain)
                        .raisedField()
                    HeaderPill("Add", isProminent: true) {
                        let first = custom.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)
                        if !first.isEmpty { onPick(String(first)) }
                    }
                    .disabled(custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, Space.s4)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: Space.s3) {
                    ForEach(Self.choices, id: \.self) { emoji in
                        Button {
                            onPick(emoji)
                        } label: {
                            Text(emoji)
                                .font(.title)
                                .frame(width: 44, height: 44)
                                .background(theme.highlight.color, in: Circle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityLabel(emoji)
                    }
                }
                .padding(.horizontal, Space.s4)
                Spacer()
            }
            .padding(.top, Space.s3)
            .background(Backdrop())
            .sheetHeader("React", close: "Cancel", onClose: onClose)
        }
    }
}

/// Selectable text sheet so part of a long message can be copied (MSG-17).
private struct SelectableMessageSheet: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                #if os(iOS)
                MessageSelectionView(text: text)
                    .padding(Space.s4)
                #else
                Text(text)
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.s4)
                #endif
            }
            .background(Backdrop())
            .sheetHeader("Select text", close: "Done", onClose: onClose) {
                HeaderPill("Copy all") {
                    Clipboard.copy(text)
                    onClose()
                }
            }
        }
    }
}

#if os(iOS)
import UIKit

private struct MessageSelectionView: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        view.textColor = UIColor(Theme.current.textPrimary.color)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}
#endif

extension ChatMessage {
    var isDocumentPin: Bool {
        SharedContentLink.parse(body)?.roomLink?.kind == .doc ||
            (kind == .text && attachmentName != nil && !VoiceAttachmentMeta.isVoiceFilename(attachmentName))
    }

    func pinDetail(sender: String) -> String {
        let who = isDocumentPin ? "Doc" : isOwn ? "You" : String(sender.split(separator: " ").first ?? "")
        return "\(who), \(MessagesTime.result(time))"
    }
}

extension ChatModel {
    var transcriptAlignment: Alignment { channelAccess == nil ? .bottom : .top }
    var offersVoiceCall: Bool { !isGroup && otherPerson != nil && extraPeople.isEmpty }
}
